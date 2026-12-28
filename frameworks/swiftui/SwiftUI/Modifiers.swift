// LogicBridge SwiftUI — Modifiers.swift
// Insettable shapes, the shape views of the newer SDKs, shape backgrounds/overlays and small general modifiers.
import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import AppKit

// MARK: - Insettable shapes

public protocol InsettableShape: Shape {
    associatedtype InsetShape: InsettableShape
    func inset(by amount: CGFloat) -> InsetShape
}

@inline(__always) private func _inset(_ r: CGRect, _ amount: CGFloat) -> CGRect {
    _rect(r.origin.x + amount, r.origin.y + amount, max(0, r.size.width - 2 * amount), max(0, r.size.height - 2 * amount))
}

extension Rectangle: InsettableShape {
    @inlinable public func inset(by amount: CGFloat) -> some InsettableShape { _Inset(amount: amount) }
    @usableFromInline
    @frozen
    internal struct _Inset: InsettableShape {
        @usableFromInline internal var amount: CGFloat
        @inlinable internal init(amount: CGFloat) { self.amount = amount }
        @usableFromInline internal func path(in rect: CGRect) -> Path { Rectangle().path(in: _inset(rect, amount)) }
        @inlinable internal func inset(by amount: CGFloat) -> _Inset {
            var copy = self
            copy.amount += amount
            return copy
        }
        @usableFromInline internal typealias AnimatableData = EmptyAnimatableData
        @usableFromInline internal typealias Body = _ShapeView<_Inset, ForegroundStyle>
    }
}

extension RoundedRectangle: InsettableShape {
    @inlinable public func inset(by amount: CGFloat) -> some InsettableShape { _Inset(base: self, amount: amount) }
    @usableFromInline
    @frozen
    internal struct _Inset: InsettableShape {
        @usableFromInline internal var base: RoundedRectangle
        @usableFromInline internal var amount: CGFloat
        @inlinable internal init(base: RoundedRectangle, amount: CGFloat) { (self.base, self.amount) = (base, amount) }
        @usableFromInline internal func path(in rect: CGRect) -> Path {
            RoundedRectangle(cornerSize: CGSize(width: max(0, base.cornerSize.width - amount), height: max(0, base.cornerSize.height - amount)),
                             style: base.style).path(in: _inset(rect, amount))
        }
        @inlinable internal func inset(by amount: CGFloat) -> _Inset {
            var copy = self
            copy.amount += amount
            return copy
        }
        @usableFromInline internal typealias AnimatableData = EmptyAnimatableData
        @usableFromInline internal typealias Body = _ShapeView<_Inset, ForegroundStyle>
    }
}

extension Capsule: InsettableShape {
    @inlinable public func inset(by amount: CGFloat) -> some InsettableShape { _Inset(amount: amount) }
    @usableFromInline
    @frozen
    internal struct _Inset: InsettableShape {
        @usableFromInline internal var amount: CGFloat
        @inlinable internal init(amount: CGFloat) { self.amount = amount }
        @usableFromInline internal func path(in rect: CGRect) -> Path { Capsule().path(in: _inset(rect, amount)) }
        @inlinable internal func inset(by amount: CGFloat) -> _Inset {
            var copy = self
            copy.amount += amount
            return copy
        }
        @usableFromInline internal typealias AnimatableData = EmptyAnimatableData
        @usableFromInline internal typealias Body = _ShapeView<_Inset, ForegroundStyle>
    }
}

extension Ellipse: InsettableShape {
    @inlinable public func inset(by amount: CGFloat) -> some InsettableShape { _Inset(amount: amount) }
    @usableFromInline
    @frozen
    internal struct _Inset: InsettableShape {
        @usableFromInline internal var amount: CGFloat
        @inlinable internal init(amount: CGFloat) { self.amount = amount }
        @usableFromInline internal func path(in rect: CGRect) -> Path { Ellipse().path(in: _inset(rect, amount)) }
        @inlinable internal func inset(by amount: CGFloat) -> _Inset {
            var copy = self
            copy.amount += amount
            return copy
        }
        @usableFromInline internal typealias AnimatableData = EmptyAnimatableData
        @usableFromInline internal typealias Body = _ShapeView<_Inset, ForegroundStyle>
    }
}

extension Circle: InsettableShape {
    @inlinable public func inset(by amount: CGFloat) -> some InsettableShape { _Inset(amount: amount) }
    @usableFromInline
    @frozen
    internal struct _Inset: InsettableShape {
        @usableFromInline internal var amount: CGFloat
        @inlinable internal init(amount: CGFloat) { self.amount = amount }
        @usableFromInline internal func path(in rect: CGRect) -> Path { Circle().path(in: _inset(rect, amount)) }
        @inlinable internal func inset(by amount: CGFloat) -> _Inset {
            var copy = self
            copy.amount += amount
            return copy
        }
        @usableFromInline internal typealias AnimatableData = EmptyAnimatableData
        @usableFromInline internal typealias Body = _ShapeView<_Inset, ForegroundStyle>
    }
}

extension InsettableShape {
    @inlinable public func strokeBorder<S: ShapeStyle>(_ content: S, style: StrokeStyle, antialiased: Bool = true) -> some View {
        inset(by: style.lineWidth * 0.5).stroke(style: style).fill(content, style: FillStyle(antialiased: antialiased))
    }
    @inlinable public func strokeBorder<S: ShapeStyle>(_ content: S, lineWidth: CGFloat = 1, antialiased: Bool = true) -> some View {
        strokeBorder(content, style: StrokeStyle(lineWidth: lineWidth), antialiased: antialiased)
    }
}

// MARK: - Shape views (the return types of fill/stroke in the newer SDKs)

public protocol ShapeView: View {
    associatedtype Content: Shape
    var shape: Content { get }
}

@frozen
public struct FillShapeView<Content: Shape, Style: ShapeStyle, Background: View>: ShapeView {
    @usableFromInline internal typealias ViewType = ModifiedContent<_ShapeView<Content, Style>, _BackgroundModifier<Background>>
    @usableFromInline internal var view: ViewType
    @_alwaysEmitIntoClient public var shape: Content {
        get { view.content.shape }
        set { view.content.shape = newValue }
    }
    @_alwaysEmitIntoClient public init(shape: Content, style: Style, fillStyle: FillStyle, background: Background) {
        view = .init(content: _ShapeView(shape: shape, style: style, fillStyle: fillStyle), modifier: .init(background: background))
    }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension FillShapeView: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { _resolveView(view, ctx.child(0)) }
}

@frozen
public struct StrokeShapeView<Content: Shape, Style: ShapeStyle, Background: View>: ShapeView {
    @usableFromInline internal typealias ViewType = ModifiedContent<_ShapeView<_StrokedShape<Content>, Style>, _BackgroundModifier<Background>>
    @usableFromInline internal var view: ViewType
    @_alwaysEmitIntoClient public var shape: Content {
        get { view.content.shape.shape }
        set { view.content.shape.shape = newValue }
    }
    @_alwaysEmitIntoClient public init(shape: Content, style: Style, strokeStyle: StrokeStyle, isAntialiased: Bool, background: Background) {
        view = .init(content: _ShapeView(shape: _StrokedShape(shape: shape, style: strokeStyle), style: style,
                                         fillStyle: .init(antialiased: isAntialiased)),
                     modifier: .init(background: background))
    }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension StrokeShapeView: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { _resolveView(view, ctx.child(0)) }
}

@frozen
public struct StrokeBorderShapeView<Content: InsettableShape, Style: ShapeStyle, Background: View>: ShapeView {
    @usableFromInline internal typealias ViewType = ModifiedContent<_ShapeView<_StrokedShape<Content.InsetShape>, Style>, _BackgroundModifier<Background>>
    public var shape: Content
    @usableFromInline internal var view: ViewType
    @_alwaysEmitIntoClient public init(shape: Content, style: Style, strokeStyle: StrokeStyle, isAntialiased: Bool, background: Background) {
        self.shape = shape
        view = .init(content: _ShapeView(shape: _StrokedShape(shape: shape.inset(by: strokeStyle.lineWidth * 0.5), style: strokeStyle),
                                         style: style, fillStyle: .init(antialiased: isAntialiased)),
                     modifier: .init(background: background))
    }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension StrokeBorderShapeView: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { _resolveView(view, ctx.child(0)) }
}

// MARK: - Shape backgrounds and overlays

@frozen
public struct _BackgroundShapeModifier<Style: ShapeStyle, Bounds: Shape>: ViewModifier {
    public var style: Style
    public var shape: Bounds
    public var fillStyle: FillStyle
    @inlinable public init(style: Style, shape: Bounds, fillStyle: FillStyle) {
        self.style = style
        self.shape = shape
        self.fillStyle = fillStyle
    }
    public typealias Body = Never
}
extension _BackgroundShapeModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let color = _resolveStyle(style, ctx.env)
        return content(ctx).map { _LayeredElement(primary: $0, secondary: _ShapeElement(shape: shape, color: color), inFront: false, alignment: .center) }
    }
}

@frozen
public struct _InsettableBackgroundShapeModifier<Style: ShapeStyle, Bounds: InsettableShape>: ViewModifier {
    public var style: Style
    public var shape: Bounds
    public var fillStyle: FillStyle
    @inlinable public init(style: Style, shape: Bounds, fillStyle: FillStyle) {
        self.style = style
        self.shape = shape
        self.fillStyle = fillStyle
    }
    public typealias Body = Never
}
extension _InsettableBackgroundShapeModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let color = _resolveStyle(style, ctx.env)
        return content(ctx).map { _LayeredElement(primary: $0, secondary: _ShapeElement(shape: shape, color: color), inFront: false, alignment: .center) }
    }
}

@frozen
public struct _OverlayShapeModifier<Style: ShapeStyle, Bounds: Shape>: ViewModifier {
    public var style: Style
    public var shape: Bounds
    public var fillStyle: FillStyle
    @inlinable public init(style: Style, shape: Bounds, fillStyle: FillStyle) {
        self.style = style
        self.shape = shape
        self.fillStyle = fillStyle
    }
    public typealias Body = Never
}
extension _OverlayShapeModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let color = _resolveStyle(style, ctx.env)
        return content(ctx).map { _LayeredElement(primary: $0, secondary: _ShapeElement(shape: shape, color: color), inFront: true, alignment: .center) }
    }
}

extension View {
    @inlinable public func background<S: ShapeStyle, T: Shape>(_ style: S, in shape: T, fillStyle: FillStyle = FillStyle()) -> ModifiedContent<Self, _BackgroundShapeModifier<S, T>> {
        modifier(_BackgroundShapeModifier(style: style, shape: shape, fillStyle: fillStyle))
    }
    @inlinable public func overlay<S: ShapeStyle, T: Shape>(_ style: S, in shape: T, fillStyle: FillStyle = FillStyle()) -> ModifiedContent<Self, _OverlayShapeModifier<S, T>> {
        modifier(_OverlayShapeModifier(style: style, shape: shape, fillStyle: fillStyle))
    }
}

// MARK: - Multi-level foreground styles (the first level is used; lower levels need hierarchical rendering)

@frozen
public struct _ForegroundStyleModifier2<S1: ShapeStyle, S2: ShapeStyle>: ViewModifier {
    public var primary: S1
    public var secondary: S2
    @inlinable public init(primary: S1, secondary: S2) {
        self.primary = primary
        self.secondary = secondary
    }
    public typealias Body = Never
}
extension _ForegroundStyleModifier2: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        var inner = ctx
        if let resolved = _resolveStyle(primary, ctx.env) { inner.env._foregroundColor = Color(resolved.color) }
        inner.env._secondForeground = _resolveStyle(secondary, ctx.env).map { Color($0.color) }
        return content(inner)
    }
}

@frozen
public struct _ForegroundStyleModifier3<S1: ShapeStyle, S2: ShapeStyle, S3: ShapeStyle>: ViewModifier {
    public var primary: S1
    public var secondary: S2
    public var tertiary: S3
    @inlinable public init(primary: S1, secondary: S2, tertiary: S3) {
        self.primary = primary
        self.secondary = secondary
        self.tertiary = tertiary
    }
    public typealias Body = Never
}
extension _ForegroundStyleModifier3: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        var inner = ctx
        if let resolved = _resolveStyle(primary, ctx.env) { inner.env._foregroundColor = Color(resolved.color) }
        inner.env._secondForeground = _resolveStyle(secondary, ctx.env).map { Color($0.color) }
        return content(inner)
    }
}

extension View {
    @inlinable public func foregroundStyle<S1: ShapeStyle, S2: ShapeStyle>(_ primary: S1, _ secondary: S2) -> ModifiedContent<Self, _ForegroundStyleModifier2<S1, S2>> {
        modifier(_ForegroundStyleModifier2(primary: primary, secondary: secondary))
    }
}

// MARK: - Small modifiers

internal final class _HiddenElement: _WrapperElement {
    override var paints: Bool { true }
    override func ink(_ below: CGRect) -> CGRect { _noInk }
    override func paintsLike(_ other: _Element) -> Bool { true }
    override func draw(_ dc: _DrawContext) {}
    override func hit(_ point: CGPoint) -> _InteractiveElement? { nil }
}

@frozen
public struct _HiddenModifier: ViewModifier {
    @inlinable public init() {}
    public typealias Body = Never
}
extension _HiddenModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] { content(ctx).map { _HiddenElement($0) } }
}

@frozen
public struct _ContentShapeModifier<ContentShape: Shape>: ViewModifier {
    public var shape: ContentShape
    public var eoFill: Bool
    @inlinable public init(shape: ContentShape, eoFill: Bool = false) {
        self.shape = shape
        self.eoFill = eoFill
    }
    public typealias Body = Never
}
extension _ContentShapeModifier: _PrimitiveModifier {
    // Hit testing uses the element's rectangle here, whatever the shape.
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] { content(ctx) }
}

@frozen
public struct _EnvironmentKeyTransformModifier<Value>: ViewModifier {
    public var keyPath: WritableKeyPath<EnvironmentValues, Value>
    public var transform: (inout Value) -> Void
    @inlinable public init(keyPath: WritableKeyPath<EnvironmentValues, Value>, transform: @escaping (inout Value) -> Void) {
        self.keyPath = keyPath
        self.transform = transform
    }
    public typealias Body = Never
}
extension _EnvironmentKeyTransformModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        var inner = ctx
        transform(&inner.env[keyPath: keyPath])
        return content(inner)
    }
}

/// Runs `appear` when the view first shows up in the tree and `disappear` when it leaves it.
internal final class _AppearanceToken {
    var disappear: (() -> Void)?
    deinit { disappear?() }
}

@frozen
public struct _AppearanceActionModifier: ViewModifier {
    public var appear: (() -> Void)?
    public var disappear: (() -> Void)?
    @inlinable public init(appear: (() -> Void)? = nil, disappear: (() -> Void)? = nil) {
        self.appear = appear
        self.disappear = disappear
    }
    public typealias Body = Never
}
extension _AppearanceActionModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let path = ctx.path.appending(-1000)
        let appear = self.appear
        let token: _AppearanceToken = ctx.host.slot(path) {
            if let appear = appear { DispatchQueue.main.async(execute: appear) }
            return _AppearanceToken()
        }
        token.disappear = disappear
        return content(ctx)
    }
}

extension View {
    @inlinable public func hidden() -> some View { modifier(_HiddenModifier()) }
    @inlinable public func contentShape<S: Shape>(_ shape: S, eoFill: Bool = false) -> some View {
        modifier(_ContentShapeModifier(shape: shape, eoFill: eoFill))
    }
    @inlinable public func transformEnvironment<V>(_ keyPath: WritableKeyPath<EnvironmentValues, V>, transform: @escaping (inout V) -> Void) -> ModifiedContent<Self, _EnvironmentKeyTransformModifier<V>> {
        modifier(_EnvironmentKeyTransformModifier(keyPath: keyPath, transform: transform))
    }
    @inlinable public func onAppear(perform action: (() -> Void)? = nil) -> some View {
        modifier(_AppearanceActionModifier(appear: action, disappear: nil))
    }
    @inlinable public func onDisappear(perform action: (() -> Void)? = nil) -> some View {
        modifier(_AppearanceActionModifier(appear: nil, disappear: action))
    }
}

// MARK: - Traits

public protocol _ViewTraitKey {
    associatedtype Value
    static var defaultValue: Value { get }
}

@usableFromInline
internal struct LayoutPriorityTraitKey: _ViewTraitKey {
    @inlinable internal static var defaultValue: Double { 0.0 }
}

@usableFromInline
internal struct ZIndexTraitKey: _ViewTraitKey {
    @inlinable internal static var defaultValue: Double { 0.0 }
}

@frozen
public struct _TraitWritingModifier<Trait: _ViewTraitKey>: ViewModifier {
    public let value: Trait.Value
    @inlinable public init(value: Trait.Value) { self.value = value }
    public typealias Body = Never
}
extension _TraitWritingModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let elements = content(ctx)
        if Trait.self == LayoutPriorityTraitKey.self, let priority = value as? Double {
            for element in elements { element.layoutPriority = priority }
        } else if let tagged = value as? _TagValue {
            if let tag = tagged._anyTag { for element in elements { element.traits[_tagTraitID] = tag } }
        } else {
            for element in elements { element.traits[ObjectIdentifier(Trait.self)] = value }
        }
        return elements
    }
}

extension View {
    @inlinable public func _trait<K: _ViewTraitKey>(_ key: K.Type, _ value: K.Value) -> some View {
        modifier(_TraitWritingModifier<K>(value: value))
    }
    @inlinable public func layoutPriority(_ value: Double) -> some View { _trait(LayoutPriorityTraitKey.self, value) }
    @inlinable public func zIndex(_ value: Double) -> some View { _trait(ZIndexTraitKey.self, value) }
}

// MARK: - Safe area (only the title bar over the content of a window whose content reaches under it; other edges have no unsafe regions)

/// R562: what ignores the safe area and begins where it does (at the top of the window's content) reaches up under the title bar, as high as it wants to be with
/// that much more room. Its own size counts without the title bar.
internal final class _SafeAreaIgnoringElement: _WrapperElement {
    let host: _Host
    init(_ child: _Element, host: _Host) { self.host = host; super.init(child) }
    override func place(in rect: CGRect) {
        frame = rect
        child.place(in: childRect(rect.size))
    }
    override func childRect(_ size: CGSize) -> CGRect {
        guard host.safeTop > 0, frame.origin.y == 0 || host.root === self else { return _rect(0, 0, size.width, size.height) }
        let wanted = child.sizeThatFits(_Proposal(CGSize(width: size.width, height: size.height + host.safeTop)))
        return _rect(0, -host.safeTop, size.width, wanted.height)
    }
}

@frozen
public struct SafeAreaRegions: OptionSet {
    public let rawValue: UInt
    @inlinable public init(rawValue: UInt) { self.rawValue = rawValue }
    public static let container = SafeAreaRegions(rawValue: 1 << 0)
    public static let keyboard = SafeAreaRegions(rawValue: 1 << 1)
    public static let all = SafeAreaRegions(rawValue: .max)
}

@frozen
public struct _SafeAreaRegionsIgnoringLayout: ViewModifier {
    public var regions: SafeAreaRegions
    public var edges: Edge.Set
    @inlinable public init(regions: SafeAreaRegions, edges: Edge.Set) {
        self.regions = regions
        self.edges = edges
    }
    public typealias Body = Never
}
extension _SafeAreaRegionsIgnoringLayout: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        guard edges.contains(.top), ctx.host.safeTop > 0 else { return content(ctx) }
        return content(ctx).map { _SafeAreaIgnoringElement($0, host: ctx.host) }
    }
}

extension View {
    @inlinable public func ignoresSafeArea(_ regions: SafeAreaRegions = .all, edges: Edge.Set = .all) -> some View {
        modifier(_SafeAreaRegionsIgnoringLayout(regions: regions, edges: edges))
    }
}
