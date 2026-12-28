// LogicBridge SwiftUI — Liquid.swift
// macOS 26 "Liquid Glass" interface that Logic Pro 13 uses (View.glassEffect, Glass, DefaultGlassEffectShape), with
// Apple's names and signatures. The even fill follows the light/dark
// appearance, with a hairline edge; the shape clip also bounds the bitmap backdrop filter.
import Swift
import Foundation
import CoreGraphics
import AppKit

internal let traceGlass = ProcessInfo.processInfo.environment["LB_TRACE_GLASS"] != nil

public struct Glass: Equatable, Sendable {
    internal var kind: Int          // 0 regular, 1 clear, 2 identity
    internal var tintColor: Color?
    internal var isInteractive: Bool
    internal init(kind: Int, tintColor: Color? = nil, isInteractive: Bool = false) {
        self.kind = kind
        self.tintColor = tintColor
        self.isInteractive = isInteractive
    }
    public static var regular: Glass { Glass(kind: 0) }
    public static var clear: Glass { Glass(kind: 1) }
    public static var identity: Glass { Glass(kind: 2) }
    public func tint(_ color: Color?) -> Glass { var g = self; g.tintColor = color; return g }
    public func interactive(_ isEnabled: Bool = true) -> Glass { var g = self; g.isInteractive = isEnabled; return g }
}

/// The shape a glass effect takes when none is given: a capsule.
public struct DefaultGlassEffectShape: Shape {
    public init() {}
    public func path(in rect: CGRect) -> Path { Capsule().path(in: rect) }
    public typealias AnimatableData = EmptyAnimatableData
    public typealias Body = _ShapeView<DefaultGlassEffectShape, ForegroundStyle>
}

/// The translucent fill of a glass effect for the current appearance.
internal struct _GlassFillStyle: ShapeStyle {
    var kind: Int
    func _apply(to shape: inout _ShapeStyle_Shape) {
        guard kind != 2 else {
            shape.result = NSColorBox(NSColor(white: 0, alpha: 0))
            return
        }
        let dark = shape.environment.colorScheme == .dark
        let clear = kind == 1
        // One even tone, as a Windows 11 card has: no light from above, no bevel.
        var paint = NSColorBox(dark ? NSColor(white: 0.25, alpha: clear ? 0.40 : 0.72)
                                    : NSColor(white: 1, alpha: clear ? 0.32 : 0.66))
        paint.glassBlurPoints = clear ? 4 : 10
        shape.result = paint
    }
}

/// The hairline around a glass effect: just enough to part it from what is behind.
internal struct _GlassEdgeStyle: ShapeStyle {
    var kind: Int
    func _apply(to shape: inout _ShapeStyle_Shape) {
        let dark = shape.environment.colorScheme == .dark
        shape.result = NSColorBox(kind == 2 ? NSColor(white: 0, alpha: 0)
                                            : dark ? NSColor(white: 1, alpha: 0.10) : NSColor(white: 0, alpha: 0.10))
    }
}

extension View {
    public func glassEffect(_ glass: Glass = .regular, in shape: some Shape = DefaultGlassEffectShape()) -> some View {
        if traceGlass { _stderr("LB_GLASS SwiftUI glassEffect kind=\(glass.kind) interactive=\(glass.isInteractive)\n") }
        let tint = glass.kind == 2 ? nil : glass.tintColor
        return self
            .background(tint?.opacity(0.4) ?? Color.clear, in: shape)
            .background(_GlassFillStyle(kind: glass.kind), in: shape)
            .overlay(shape.stroke(_GlassEdgeStyle(kind: glass.kind), lineWidth: 0.5))
    }
}
