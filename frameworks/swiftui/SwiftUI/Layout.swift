// LogicBridge SwiftUI — Layout.swift
// Axes, edges, alignment, stacks, spacers and the layout modifiers (frame, padding, offset, background, overlay ...).
import Swift
import Foundation
import CoreFoundation
import CoreGraphics

// MARK: - Axis, Edge, EdgeInsets

@frozen
public enum Axis: Int8, CaseIterable {
    case horizontal
    case vertical

    @frozen
    public struct Set: OptionSet {
        public typealias Element = Set
        public let rawValue: Int8
        public init(rawValue: Int8) { self.rawValue = rawValue }
        public static let horizontal = Set(rawValue: 1 << 0)
        public static let vertical = Set(rawValue: 1 << 1)
    }
}

@frozen
public enum Edge: Int8, CaseIterable {
    case top, leading, bottom, trailing

    @frozen
    public struct Set: OptionSet {
        public typealias Element = Set
        public let rawValue: Int8
        public init(rawValue: Int8) { self.rawValue = rawValue }
        public static let top = Set(rawValue: 1 << 0)
        public static let leading = Set(rawValue: 1 << 1)
        public static let bottom = Set(rawValue: 1 << 2)
        public static let trailing = Set(rawValue: 1 << 3)
        public static let all: Set = [.top, .leading, .bottom, .trailing]
        public static let horizontal: Set = [.leading, .trailing]
        public static let vertical: Set = [.top, .bottom]
        public init(_ e: Edge) { self.init(rawValue: 1 << e.rawValue) }
    }
}

@frozen
public struct EdgeInsets: Equatable {
    public var top: CGFloat
    public var leading: CGFloat
    public var bottom: CGFloat
    public var trailing: CGFloat

    @inlinable public init(top: CGFloat, leading: CGFloat, bottom: CGFloat, trailing: CGFloat) {
        self.top = top
        self.leading = leading
        self.bottom = bottom
        self.trailing = trailing
    }
    @inlinable public init() { self.init(top: 0, leading: 0, bottom: 0, trailing: 0) }
    @usableFromInline internal init(_all: CGFloat) { self.init(top: _all, leading: _all, bottom: _all, trailing: _all) }
}

// MARK: - Alignment

public struct ViewDimensions {
    public var width: CGFloat
    public var height: CGFloat
    private let element: _Element?
    internal init(_ size: CGSize, _ element: _Element? = nil) { width = size.width; height = size.height; self.element = element }
    public subscript(guide: HorizontalAlignment) -> CGFloat { self[explicit: guide] ?? guide.key._standard(CGSize(width: width, height: height)) }
    public subscript(guide: VerticalAlignment) -> CGFloat { self[explicit: guide] ?? guide.key._standard(CGSize(width: width, height: height)) }
    public subscript(explicit guide: HorizontalAlignment) -> CGFloat? { element?._written(guide.key, in: CGSize(width: width, height: height)) }
    public subscript(explicit guide: VerticalAlignment) -> CGFloat? { element?._written(guide.key, in: CGSize(width: width, height: height)) }
}

/// The guides some view gave a place of its own (alignmentGuide). For the others the standard place needs no search through the tree.
internal var _writtenGuides = Set<AlignmentKey>()
extension _Element {
    /// Where a view below put this guide, if one did, when this element has the given size.
    internal func _written(_ key: AlignmentKey, in size: CGSize) -> CGFloat? { key._mayBeWritten ? guide(key, in: size) : nil }
    /// Where the guide is, from the leading or the top edge.
    internal func _guide(_ key: AlignmentKey, in size: CGSize) -> CGFloat { _written(key, in: size) ?? key._standard(size) }
}

public protocol AlignmentID {
    static func defaultValue(in context: ViewDimensions) -> CGFloat
    static func _combineExplicit(childValue: CGFloat, _ n: Int, into parentValue: inout CGFloat?)
}
extension AlignmentID {
    public static func _combineExplicit(childValue: CGFloat, _ n: Int, into parentValue: inout CGFloat?) {
        parentValue = ((parentValue ?? 0) * CGFloat(n) + childValue) / CGFloat(n + 1)
    }
}

private var _customAlignmentIDs: [AlignmentID.Type] = []

/// bits: bit 0 = axis (0 horizontal, 1 vertical); the rest = index. Indices below 16 are the built-in guides.
@frozen
public struct AlignmentKey: Hashable, Comparable {
    private let bits: UInt
    internal init(index: UInt, vertical: Bool) { bits = index << 1 | (vertical ? 1 : 0) }
    internal init(id: AlignmentID.Type, vertical: Bool) {
        let found = _customAlignmentIDs.firstIndex { $0 == id }
        if found == nil { _customAlignmentIDs.append(id) }
        self.init(index: UInt(16 + (found ?? _customAlignmentIDs.count - 1)), vertical: vertical)
    }
    public static func < (lhs: AlignmentKey, rhs: AlignmentKey) -> Bool { lhs.bits < rhs.bits }
    internal var _index: UInt { bits >> 1 }
    internal var _isVertical: Bool { bits & 1 != 0 }
    /// Texts say where their baselines are.
    internal var _mayBeWritten: Bool { _index == 3 || _index == 4 || _writtenGuides.contains(self) }
    /// Where the guide sits in a view of this size that says nothing about it.
    internal func _standard(_ size: CGSize) -> CGFloat {
        if _index < 16 { return (_isVertical ? size.height : size.width) * _fraction }
        return _customAlignmentIDs[Int(_index) - 16].defaultValue(in: ViewDimensions(size))
    }
    /// The guide of several views together.
    internal func _together(_ guides: [CGFloat]) -> CGFloat? {
        guard let first = guides.first else { return nil }
        switch _index {
        case 3: return guides.reduce(first) { min($0, $1) }
        case 4: return guides.reduce(first) { max($0, $1) }
        case 0, 1, 2: return guides.reduce(0, +) / CGFloat(guides.count)
        default:
            var all: CGFloat?
            for (n, guide) in guides.enumerated() { _customAlignmentIDs[Int(_index) - 16]._combineExplicit(childValue: guide, n, into: &all) }
            return all
        }
    }
    /// Where the guide sits in a view by default, as a fraction of its width or height.
    internal var _fraction: CGFloat {
        switch _index {
        case 0: return 0
        case 1: return 0.5
        case 2: return 1
        case 3, 4: return 1      // text baselines: the bottom edge of what has no text
        default:
            let id = _customAlignmentIDs[Int(_index) - 16]
            return id.defaultValue(in: ViewDimensions(CGSize(width: 1, height: 1)))
        }
    }
}

@frozen
public struct HorizontalAlignment: Equatable {
    public let key: AlignmentKey
    public init(_ id: AlignmentID.Type) { key = AlignmentKey(id: id, vertical: false) }
    internal init(index: UInt) { key = AlignmentKey(index: index, vertical: false) }
    public static let leading = HorizontalAlignment(index: 0)
    public static let center = HorizontalAlignment(index: 1)
    public static let trailing = HorizontalAlignment(index: 2)
}

@frozen
public struct VerticalAlignment: Equatable {
    public let key: AlignmentKey
    public init(_ id: AlignmentID.Type) { key = AlignmentKey(id: id, vertical: true) }
    internal init(index: UInt) { key = AlignmentKey(index: index, vertical: true) }
    public static let top = VerticalAlignment(index: 0)
    public static let center = VerticalAlignment(index: 1)
    public static let bottom = VerticalAlignment(index: 2)
    public static let firstTextBaseline = VerticalAlignment(index: 3)
    public static let lastTextBaseline = VerticalAlignment(index: 4)
}

@frozen
public struct Alignment: Equatable {
    public var horizontal: HorizontalAlignment
    public var vertical: VerticalAlignment
    @inlinable public init(horizontal: HorizontalAlignment, vertical: VerticalAlignment) {
        self.horizontal = horizontal
        self.vertical = vertical
    }
    public static let center = Alignment(horizontal: .center, vertical: .center)
    public static let leading = Alignment(horizontal: .leading, vertical: .center)
    public static let trailing = Alignment(horizontal: .trailing, vertical: .center)
    public static let top = Alignment(horizontal: .center, vertical: .top)
    public static let bottom = Alignment(horizontal: .center, vertical: .bottom)
    public static let topLeading = Alignment(horizontal: .leading, vertical: .top)
    public static let topTrailing = Alignment(horizontal: .trailing, vertical: .top)
    public static let bottomLeading = Alignment(horizontal: .leading, vertical: .bottom)
    public static let bottomTrailing = Alignment(horizontal: .trailing, vertical: .bottom)

    /// The same for an element, whose guides may be places of its own.
    internal func _place(_ item: _Element, _ size: CGSize, in container: CGSize) -> CGRect {
        let standard = _place(size, in: container)
        let x = item._written(horizontal.key, in: size).map { horizontal.key._standard(container) - $0 }
        let y = item._written(vertical.key, in: size).map { vertical.key._standard(container) - $0 }
        return _rect(x ?? standard.origin.x, y ?? standard.origin.y, size.width, size.height)
    }
    /// The rectangle of a child of the given size aligned in a container of the given size.
    internal func _place(_ size: CGSize, in container: CGSize) -> CGRect {
        _rect((container.width - size.width) * horizontal.key._fraction,
              (container.height - size.height) * vertical.key._fraction, size.width, size.height)
    }
}

// MARK: - Stacks

public protocol _VariadicView_Root {
    static var _viewListOptions: Int { get }
}
extension _VariadicView_Root {
    public static var _viewListOptions: Int { 0 }
}

public enum _VariadicView {
    public typealias Root = _VariadicView_Root

    @frozen
    public struct Tree<Root: _VariadicView_Root, Content> {
        public var root: Root
        public var content: Content
        @inlinable internal init(root: Root, content: Content) {
            self.root = root
            self.content = content
        }
        @inlinable public init(_ root: Root, @ViewBuilder content: () -> Content) {
            self.root = root
            self.content = content()
        }
    }
}

@frozen
public struct _VStackLayout: _VariadicView_Root {
    public var alignment: HorizontalAlignment
    public var spacing: CGFloat?
    @inlinable public init(alignment: HorizontalAlignment = .center, spacing: CGFloat? = nil) {
        self.alignment = alignment
        self.spacing = spacing
    }
}

@frozen
public struct _HStackLayout: _VariadicView_Root {
    public var alignment: VerticalAlignment
    public var spacing: CGFloat?
    @inlinable public init(alignment: VerticalAlignment = .center, spacing: CGFloat? = nil) {
        self.alignment = alignment
        self.spacing = spacing
    }
}

@frozen
public struct _ZStackLayout: _VariadicView_Root {
    public var alignment: Alignment
    @inlinable public init(alignment: Alignment = .center) { self.alignment = alignment }
}

@frozen
public struct VStack<Content: View>: View {
    @usableFromInline internal var _tree: _VariadicView.Tree<_VStackLayout, Content>
    @inlinable public init(alignment: HorizontalAlignment = .center, spacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        _tree = .init(root: _VStackLayout(alignment: alignment, spacing: spacing), content: content())
    }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension VStack: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        var inner = ctx.child(0)
        inner.stackAxis = .vertical
        return [_StackElement(children: _resolveView(_tree.content, inner), axis: .vertical, spacing: _tree.root.spacing,
                              key: _tree.root.alignment.key, owner: ctx.host)]
    }
}

@frozen
public struct HStack<Content: View>: View {
    @usableFromInline internal var _tree: _VariadicView.Tree<_HStackLayout, Content>
    @inlinable public init(alignment: VerticalAlignment = .center, spacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        _tree = .init(root: _HStackLayout(alignment: alignment, spacing: spacing), content: content())
    }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension HStack: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        var inner = ctx.child(0)
        inner.stackAxis = .horizontal
        return [_StackElement(children: _resolveView(_tree.content, inner), axis: .horizontal, spacing: _tree.root.spacing,
                              key: _tree.root.alignment.key, owner: ctx.host)]
    }
}

@frozen
public struct ZStack<Content: View>: View {
    @usableFromInline internal var _tree: _VariadicView.Tree<_ZStackLayout, Content>
    @inlinable public init(alignment: Alignment = .center, @ViewBuilder content: () -> Content) {
        _tree = .init(root: _ZStackLayout(alignment: alignment), content: content())
    }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension ZStack: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        var inner = ctx.child(0)
        inner.stackAxis = nil
        return [_ZStackElement(children: _resolveView(_tree.content, inner), alignment: _tree.root.alignment)]
    }
}

// MARK: - Spacer, Divider

internal final class _SpacerElement: _Element {
    let axis: Axis?
    let minLength: CGFloat
    init(axis: Axis?, minLength: CGFloat) {
        self.axis = axis; self.minLength = minLength
        super.init()
        layoutPriority = -.infinity
    }
    override func sizeThatFits(_ p: _Proposal) -> CGSize {
        switch axis {
        case .horizontal: return CGSize(width: max(minLength, p.width ?? minLength), height: 0)
        case .vertical: return CGSize(width: 0, height: max(minLength, p.height ?? minLength))
        case nil: return CGSize(width: max(minLength, p.width ?? minLength), height: max(minLength, p.height ?? minLength))
        }
    }
    override var preferredSpacing: CGFloat? { 0 }
}

@frozen
public struct Spacer: View {
    public var minLength: CGFloat?
    @inlinable public init(minLength: CGFloat? = nil) { self.minLength = minLength }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension Spacer: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { [_SpacerElement(axis: ctx.stackAxis, minLength: minLength ?? 8)] }
}

internal final class _DividerElement: _Element, _DividerMarker {
    let horizontalLine: Bool
    let color: NSColorBox
    init(horizontalLine: Bool, color: NSColorBox) { self.horizontalLine = horizontalLine; self.color = color }
    override func sizeThatFits(_ p: _Proposal) -> CGSize {
        horizontalLine ? CGSize(width: p.width ?? 10, height: 1) : CGSize(width: 1, height: p.height ?? 10)
    }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) { color.fill(_rect(0, 0, frame.size.width, frame.size.height), dc) }
}

public struct Divider: View {
    public init() {}
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension Divider: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        [_DividerElement(horizontalLine: ctx.stackAxis != .horizontal, color: NSColorBox.separator)]
    }
}

// MARK: - Frame

internal final class _FrameElement: _WrapperElement {
    let width: CGFloat?, height: CGFloat?, alignment: Alignment
    init(_ child: _Element, width: CGFloat?, height: CGFloat?, alignment: Alignment) {
        self.width = width; self.height = height; self.alignment = alignment
        super.init(child)
    }
    override func sizeThatFits(_ p: _Proposal) -> CGSize {
        if let w = width, let h = height { return CGSize(width: w, height: h) }
        let c = child.sizeThatFits(_Proposal(width: width ?? p.width, height: height ?? p.height))
        return CGSize(width: width ?? c.width, height: height ?? c.height)
    }
    override func place(in rect: CGRect) {
        frame = rect
        child.place(in: childRect(rect.size))
    }
    override func childRect(_ size: CGSize) -> CGRect { alignment._place(child, child.sizeThatFits(_Proposal(size)), in: size) }
}

@frozen
public struct _FrameLayout: ViewModifier {
    @usableFromInline internal let width: CGFloat?
    @usableFromInline internal let height: CGFloat?
    @usableFromInline internal let alignment: Alignment
    @usableFromInline internal init(width: CGFloat?, height: CGFloat?, alignment: Alignment) {
        self.width = width
        self.height = height
        self.alignment = alignment
    }
    public typealias Body = Never
}
extension _FrameLayout: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        content(ctx).map { _FrameElement($0, width: width, height: height, alignment: alignment) }
    }
}

internal final class _FlexFrameElement: _WrapperElement {
    let layout: _FlexFrameLayout
    init(_ child: _Element, _ layout: _FlexFrameLayout) { self.layout = layout; super.init(child) }

    private static func clamp(_ value: CGFloat?, _ low: CGFloat?, _ high: CGFloat?) -> CGFloat? {
        guard var v = value else { return nil }
        if let high = high { v = min(v, high) }
        if let low = low { v = max(v, low) }
        return v
    }
    private static func resolve(proposed: CGFloat?, child: CGFloat, min low: CGFloat?, ideal: CGFloat?, max high: CGFloat?) -> CGFloat {
        guard low != nil || high != nil else { return child }
        let lower = low ?? child
        let upper = Swift.max(high ?? child, lower)
        return Swift.max(lower, Swift.min(upper, proposed ?? ideal ?? child))
    }
    private func childProposal(_ p: _Proposal) -> _Proposal {
        _Proposal(width: Self.clamp(p.width ?? layout.idealWidth, layout.minWidth, layout.maxWidth),
                  height: Self.clamp(p.height ?? layout.idealHeight, layout.minHeight, layout.maxHeight))
    }
    override func sizeThatFits(_ p: _Proposal) -> CGSize {
        let c = child.sizeThatFits(childProposal(p))
        return CGSize(width: Self.resolve(proposed: p.width, child: c.width, min: layout.minWidth, ideal: layout.idealWidth, max: layout.maxWidth),
                      height: Self.resolve(proposed: p.height, child: c.height, min: layout.minHeight, ideal: layout.idealHeight, max: layout.maxHeight))
    }
    override func place(in rect: CGRect) {
        frame = rect
        child.place(in: childRect(rect.size))
    }
    override func childRect(_ size: CGSize) -> CGRect { layout.alignment._place(child, child.sizeThatFits(childProposal(_Proposal(size))), in: size) }
    override var preferredSpacing: CGFloat? { nil }
}

@frozen
public struct _FlexFrameLayout: ViewModifier {
    @usableFromInline internal let minWidth: CGFloat?
    @usableFromInline internal let idealWidth: CGFloat?
    @usableFromInline internal let maxWidth: CGFloat?
    @usableFromInline internal let minHeight: CGFloat?
    @usableFromInline internal let idealHeight: CGFloat?
    @usableFromInline internal let maxHeight: CGFloat?
    @usableFromInline internal let alignment: Alignment
    @usableFromInline internal init(minWidth: CGFloat? = nil, idealWidth: CGFloat? = nil, maxWidth: CGFloat? = nil,
                                    minHeight: CGFloat? = nil, idealHeight: CGFloat? = nil, maxHeight: CGFloat? = nil,
                                    alignment: Alignment) {
        self.minWidth = minWidth
        self.idealWidth = idealWidth
        self.maxWidth = maxWidth
        self.minHeight = minHeight
        self.idealHeight = idealHeight
        self.maxHeight = maxHeight
        self.alignment = alignment
    }
    public typealias Body = Never
}
extension _FlexFrameLayout: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        content(ctx).map { _FlexFrameElement($0, self) }
    }
}

extension View {
    @inlinable public func frame(width: CGFloat? = nil, height: CGFloat? = nil, alignment: Alignment = .center) -> some View {
        modifier(_FrameLayout(width: width, height: height, alignment: alignment))
    }
    @inlinable public func frame(minWidth: CGFloat? = nil, idealWidth: CGFloat? = nil, maxWidth: CGFloat? = nil,
                                 minHeight: CGFloat? = nil, idealHeight: CGFloat? = nil, maxHeight: CGFloat? = nil,
                                 alignment: Alignment = .center) -> some View {
        modifier(_FlexFrameLayout(minWidth: minWidth, idealWidth: idealWidth, maxWidth: maxWidth, minHeight: minHeight,
                                  idealHeight: idealHeight, maxHeight: maxHeight, alignment: alignment))
    }
}

// MARK: - Padding

internal final class _PaddingElement: _WrapperElement {
    let insets: EdgeInsets
    init(_ child: _Element, _ insets: EdgeInsets) { self.insets = insets; super.init(child) }
    override func sizeThatFits(_ p: _Proposal) -> CGSize {
        let h = insets.leading + insets.trailing, v = insets.top + insets.bottom
        let c = child.sizeThatFits(_Proposal(width: p.width.map { max(0, $0 - h) }, height: p.height.map { max(0, $0 - v) }))
        return CGSize(width: c.width + h, height: c.height + v)
    }
    override func place(in rect: CGRect) {
        frame = rect
        child.place(in: childRect(rect.size))
    }
    override func childRect(_ size: CGSize) -> CGRect {
        _rect(insets.leading, insets.top, max(0, size.width - insets.leading - insets.trailing), max(0, size.height - insets.top - insets.bottom))
    }
    override var preferredSpacing: CGFloat? { nil }
}

@frozen
public struct _PaddingLayout: ViewModifier {
    public var edges: Edge.Set
    public var insets: EdgeInsets?
    @inlinable public init(edges: Edge.Set = .all, insets: EdgeInsets?) {
        self.edges = edges
        self.insets = insets
    }
    public typealias Body = Never
}
extension _PaddingLayout: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let base = insets ?? EdgeInsets(_all: 16)
        let applied = EdgeInsets(top: edges.contains(.top) ? base.top : 0, leading: edges.contains(.leading) ? base.leading : 0,
                                 bottom: edges.contains(.bottom) ? base.bottom : 0, trailing: edges.contains(.trailing) ? base.trailing : 0)
        return content(ctx).map { _PaddingElement($0, applied) }
    }
}

extension View {
    @inlinable public func padding(_ insets: EdgeInsets) -> ModifiedContent<Self, _PaddingLayout> {
        modifier(_PaddingLayout(insets: insets))
    }
    @inlinable public func padding(_ edges: Edge.Set = .all, _ length: CGFloat? = nil) -> some View {
        let insets = length.map { EdgeInsets(_all: $0) }
        return modifier(_PaddingLayout(edges: edges, insets: insets))
    }
    @inlinable public func padding(_ length: CGFloat) -> some View {
        padding(.all, length)
    }
}

// MARK: - Offset, opacity

internal final class _OffsetElement: _WrapperElement {
    let offset: CGSize
    init(_ child: _Element, _ offset: CGSize) { self.offset = offset; super.init(child) }
    override func place(in rect: CGRect) {
        frame = rect
        child.place(in: _rect(offset.width, offset.height, rect.size.width, rect.size.height))
    }
}

@frozen
public struct _OffsetEffect: ViewModifier, Equatable {
    public var offset: CGSize
    @inlinable public init(offset: CGSize) { self.offset = offset }
    public typealias Body = Never
    public static func == (a: _OffsetEffect, b: _OffsetEffect) -> Bool { a.offset.width == b.offset.width && a.offset.height == b.offset.height }
}
extension _OffsetEffect: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        content(ctx).map { _OffsetElement($0, offset) }
    }
}

internal final class _OpacityElement: _WrapperElement {
    let opacity: CGFloat
    init(_ child: _Element, _ opacity: CGFloat) { self.opacity = opacity; super.init(child) }
    override func paintsLike(_ other: _Element) -> Bool { (other as? _OpacityElement)?.opacity == opacity }
    override func ink(_ below: CGRect) -> CGRect { opacity <= 0 ? _noInk : below }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        if opacity <= 0 { return }
        let saved = dc.opacity
        dc.opacity = saved * opacity
        super.draw(dc)
        dc.opacity = saved
    }
    override func hit(_ point: CGPoint) -> _InteractiveElement? { opacity <= 0 ? nil : super.hit(point) }
}

@frozen
public struct _OpacityEffect: ViewModifier, Equatable {
    public var opacity: Double
    @inlinable public init(opacity: Double) { self.opacity = opacity }
    public typealias Body = Never
}
extension _OpacityEffect: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        content(ctx).map { _OpacityElement($0, CGFloat(opacity)) }
    }
}

extension View {
    @inlinable public func offset(_ offset: CGSize) -> ModifiedContent<Self, _OffsetEffect> { modifier(_OffsetEffect(offset: offset)) }
    @inlinable public func offset(x: CGFloat = 0, y: CGFloat = 0) -> some View { offset(CGSize(width: x, height: y)) }
    @inlinable public func opacity(_ opacity: Double) -> some View { modifier(_OpacityEffect(opacity: opacity)) }
}

// MARK: - Background, overlay

/// The primary child decides the size; the secondary one is proposed that size and drawn behind or in front.
internal final class _LayeredElement: _Element {
    let primary: _Element, secondary: _Element
    let secondaryInFront: Bool
    let alignment: Alignment
    init(primary: _Element, secondary: _Element, inFront: Bool, alignment: Alignment) {
        self.primary = primary; self.secondary = secondary; self.secondaryInFront = inFront; self.alignment = alignment
        super.init()
        layoutPriority = primary.layoutPriority
    }
    override var children: [_Element] { secondaryInFront ? [primary, secondary] : [secondary, primary] }
    override func sizeThatFits(_ p: _Proposal) -> CGSize { primary.sizeThatFits(p) }
    override func place(in rect: CGRect) {
        frame = rect
        primary.place(in: _rect(0, 0, rect.size.width, rect.size.height))
        let size = secondary.sizeThatFits(_Proposal(rect.size))
        // The guide of the view behind or in front meets that of the first one.
        var place = alignment._place(secondary, size, in: rect.size)
        if let x = primary._written(alignment.horizontal.key, in: rect.size) { place.origin.x += x - alignment.horizontal.key._standard(rect.size) }
        if let y = primary._written(alignment.vertical.key, in: rect.size) { place.origin.y += y - alignment.vertical.key._standard(rect.size) }
        secondary.place(in: place)
    }
    override func guide(_ key: AlignmentKey, in size: CGSize) -> CGFloat? { primary.guide(key, in: size) }
    override var preferredSpacing: CGFloat? { primary.preferredSpacing }
}

@frozen
public struct _BackgroundModifier<Background: View>: ViewModifier {
    public var background: Background
    public var alignment: Alignment
    @inlinable public init(background: Background, alignment: Alignment = .center) {
        self.background = background
        self.alignment = alignment
    }
    public typealias Body = Never
}
extension _BackgroundModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        var inner = ctx.child(1); inner.stackAxis = nil
        let back = _single(_resolveView(background, inner))
        return content(ctx).map { _LayeredElement(primary: $0, secondary: back, inFront: false, alignment: alignment) }
    }
}

@frozen
public struct _OverlayModifier<Overlay: View>: ViewModifier {
    public var overlay: Overlay
    public var alignment: Alignment
    @inlinable public init(overlay: Overlay, alignment: Alignment = .center) {
        self.overlay = overlay
        self.alignment = alignment
    }
    public typealias Body = Never
}
extension _OverlayModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        var inner = ctx.child(1); inner.stackAxis = nil
        let front = _single(_resolveView(overlay, inner))
        return content(ctx).map { _LayeredElement(primary: $0, secondary: front, inFront: true, alignment: alignment) }
    }
}

extension View {
    @inlinable public func background<Background: View>(_ background: Background, alignment: Alignment = .center) -> some View {
        modifier(_BackgroundModifier(background: background, alignment: alignment))
    }
    @inlinable public func overlay<Overlay: View>(_ overlay: Overlay, alignment: Alignment = .center) -> some View {
        modifier(_OverlayModifier(overlay: overlay, alignment: alignment))
    }
}

// MARK: - Fixed size, layout priority

internal final class _FixedSizeElement: _WrapperElement {
    let horizontal: Bool, vertical: Bool
    init(_ child: _Element, horizontal: Bool, vertical: Bool) { self.horizontal = horizontal; self.vertical = vertical; super.init(child) }
    override func sizeThatFits(_ p: _Proposal) -> CGSize {
        child.sizeThatFits(_Proposal(width: horizontal ? nil : p.width, height: vertical ? nil : p.height))
    }
    override func place(in rect: CGRect) {
        frame = rect
        child.place(in: childRect(rect.size))
    }
    override func childRect(_ size: CGSize) -> CGRect {
        Alignment.center._place(child.sizeThatFits(_Proposal(width: horizontal ? nil : size.width, height: vertical ? nil : size.height)), in: size)
    }
}

@frozen
public struct _FixedSizeLayout: ViewModifier {
    @usableFromInline internal var horizontal: Bool
    @usableFromInline internal var vertical: Bool
    @inlinable public init(horizontal: Bool = true, vertical: Bool = true) {
        self.horizontal = horizontal
        self.vertical = vertical
    }
    public typealias Body = Never
}
extension _FixedSizeLayout: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        content(ctx).map { _FixedSizeElement($0, horizontal: horizontal, vertical: vertical) }
    }
}

extension View {
    @inlinable public func fixedSize(horizontal: Bool, vertical: Bool) -> some View {
        modifier(_FixedSizeLayout(horizontal: horizontal, vertical: vertical))
    }
    @inlinable public func fixedSize() -> ModifiedContent<Self, _FixedSizeLayout> { modifier(_FixedSizeLayout()) }
}
