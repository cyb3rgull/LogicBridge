// LogicBridge SwiftUI — Styles.swift
// Shape styles beyond Color, style-writing modifiers, aspect ratio and the bordered button styles.
import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import AppKit

// MARK: - Shape styles

public struct TintShapeStyle: ShapeStyle {
    public init() {}
    public func _apply(to shape: inout _ShapeStyle_Shape) {
        shape.result = Color.accentColor.provider.resolve(shape.environment)
    }
}
extension ShapeStyle where Self == TintShapeStyle {
    public static var tint: Self { Self() }
}

@frozen
public struct BackgroundStyle: ShapeStyle {
    @inlinable public init() {}
    public func _apply(to shape: inout _ShapeStyle_Shape) { shape.result = NSColorBox(NSColor.windowBackgroundColor) }
}

@frozen
public struct HierarchicalShapeStyle: ShapeStyle {
    @usableFromInline internal var id: UInt32
    @inlinable internal init(id: UInt32) { self.id = id }
    @inlinable public static var primary: HierarchicalShapeStyle { HierarchicalShapeStyle(id: 0) }
    @inlinable public static var secondary: HierarchicalShapeStyle { HierarchicalShapeStyle(id: 1) }
    @inlinable public static var tertiary: HierarchicalShapeStyle { HierarchicalShapeStyle(id: 2) }
    @inlinable public static var quaternary: HierarchicalShapeStyle { HierarchicalShapeStyle(id: 3) }
    public func _apply(to shape: inout _ShapeStyle_Shape) {
        // Levels of the current foreground style: full, then the label opacities macOS uses for the lower levels.
        let base = (shape.environment._foregroundColor ?? .primary).provider.resolve(shape.environment)
        let opacity: [CGFloat] = [1, 0.5, 0.25, 0.18]
        shape.result = base.withOpacity(opacity[Int(min(id, 3))])
    }
}

@frozen
public struct _ForegroundStyleModifier<Style: ShapeStyle>: ViewModifier {
    public var style: Style
    @inlinable public init(style: Style) { self.style = style }
    public typealias Body = Never
}
extension _ForegroundStyleModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        var inner = ctx
        if let resolved = _resolveStyle(style, ctx.env) { inner.env._foregroundColor = Color(resolved.color) }
        if ctx.env._secondForeground != nil { inner.env._secondForeground = nil }
        return content(inner)
    }
}

@frozen
public struct _BackgroundStyleModifier<Style: ShapeStyle>: ViewModifier {
    public var style: Style
    public var ignoresSafeAreaEdges: Edge.Set
    @inlinable public init(style: Style, ignoresSafeAreaEdges: Edge.Set) {
        self.style = style
        self.ignoresSafeAreaEdges = ignoresSafeAreaEdges
    }
    public typealias Body = Never
}
extension _BackgroundStyleModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        guard let color = _resolveStyle(style, ctx.env) else { return content(ctx) }
        return content(ctx).map { _LayeredElement(primary: $0, secondary: _FillElement(color), inFront: false, alignment: .center) }
    }
}

extension View {
    @inlinable public func foregroundStyle<S: ShapeStyle>(_ style: S) -> some View {
        modifier(_ForegroundStyleModifier(style: style))
    }
    @inlinable public func background<S: ShapeStyle>(_ style: S, ignoresSafeAreaEdges edges: Edge.Set = .all) -> some View {
        modifier(_BackgroundStyleModifier(style: style, ignoresSafeAreaEdges: edges))
    }
}

// MARK: - Aspect ratio

@frozen
public enum ContentMode: Hashable, CaseIterable {
    case fit
    case fill
}

internal final class _AspectRatioElement: _WrapperElement {
    let ratio: CGFloat?
    let mode: ContentMode
    init(_ child: _Element, ratio: CGFloat?, mode: ContentMode) { self.ratio = ratio; self.mode = mode; super.init(child) }

    private func fitted(_ p: _Proposal) -> CGSize {
        let ideal = child.sizeThatFits(.unspecified)
        let r = ratio ?? (ideal.height > 0 ? ideal.width / ideal.height : 1)
        guard r > 0 else { return ideal }
        switch (p.width, p.height) {
        case (nil, nil): return ratio == nil ? ideal : CGSize(width: ideal.width, height: ideal.width / r)
        case (let w?, nil): return CGSize(width: w, height: w / r)
        case (nil, let h?): return CGSize(width: h * r, height: h)
        case (let w?, let h?):
            let widthLimited = (w / r <= h) == (mode == .fit)
            return widthLimited ? CGSize(width: w, height: w / r) : CGSize(width: h * r, height: h)
        }
    }
    override func sizeThatFits(_ p: _Proposal) -> CGSize { child.sizeThatFits(_Proposal(fitted(p))) }
    override func place(in rect: CGRect) {
        frame = rect
        child.place(in: childRect(rect.size))
    }
    override func childRect(_ size: CGSize) -> CGRect { Alignment.center._place(child.sizeThatFits(_Proposal(fitted(_Proposal(size)))), in: size) }
}

@frozen
public struct _AspectRatioLayout: ViewModifier {
    public var aspectRatio: CGFloat?
    public var contentMode: ContentMode
    @inlinable public init(aspectRatio: CGFloat? = nil, contentMode: ContentMode) {
        self.aspectRatio = aspectRatio
        self.contentMode = contentMode
    }
    public typealias Body = Never
}
extension _AspectRatioLayout: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        content(ctx).map { _AspectRatioElement($0, ratio: aspectRatio, mode: contentMode) }
    }
}

extension View {
    @inlinable public func aspectRatio(_ aspectRatio: CGFloat? = nil, contentMode: ContentMode) -> some View {
        modifier(_AspectRatioLayout(aspectRatio: aspectRatio, contentMode: contentMode))
    }
    @inlinable public func aspectRatio(_ aspectRatio: CGSize, contentMode: ContentMode) -> ModifiedContent<Self, _AspectRatioLayout> {
        modifier(_AspectRatioLayout(aspectRatio: aspectRatio.width / aspectRatio.height, contentMode: contentMode))
    }
    @inlinable public func scaledToFit() -> ModifiedContent<Self, _AspectRatioLayout> { modifier(_AspectRatioLayout(aspectRatio: nil, contentMode: .fit)) }
    @inlinable public func scaledToFill() -> ModifiedContent<Self, _AspectRatioLayout> { modifier(_AspectRatioLayout(aspectRatio: nil, contentMode: .fill)) }
}

// MARK: - Bordered button styles

/// The filled, accent-coloured bezel of a prominent macOS push button.
internal final class _ProminentBezelElement: _Element {
    let color: NSColorBox
    let pressed: Bool
    init(color: NSColorBox, pressed: Bool) { self.color = color; self.pressed = pressed }
    override func sizeThatFits(_ p: _Proposal) -> CGSize { CGSize(width: p.width ?? 10, height: p.height ?? 10) }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        let path = NSBezierPath(roundedRect: _rect(0, 0, frame.size.width, frame.size.height), xRadius: 5, yRadius: 5)
        color.nsColor(dc).setFill()
        path.fill()
        if pressed {
            NSColorBox(NSColor(white: 0, alpha: 0.15)).nsColor(dc).setFill()
            path.fill()
        }
    }
}

public struct BorderedProminentButtonStyle: PrimitiveButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { configuration.label }
}

public struct BorderedButtonStyle: PrimitiveButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { configuration.label }
}

internal func _prominentButtonStyle() -> _AnyButtonStyle {
    _AnyButtonStyle(make: { label, _, pressed, _, ctx in
        var labelCtx = ctx
        labelCtx.env._foregroundColor = .white
        let content = _PaddingElement(_single(label.resolve(labelCtx)), EdgeInsets(top: 3, leading: 12, bottom: 3, trailing: 12))
        let bezel = _ProminentBezelElement(color: Color.accentColor.provider.resolve(ctx.env), pressed: pressed)
        return [_LayeredElement(primary: content, secondary: bezel, inFront: false, alignment: .center)]
    }, primitive: false)
}
