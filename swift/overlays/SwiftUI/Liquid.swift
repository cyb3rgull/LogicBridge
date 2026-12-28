// LogicBridge SwiftUI — Liquid.swift
// macOS 26 "Liquid Glass" interface that Logic Pro 13 uses (View.glassEffect, Glass, DefaultGlassEffectShape), with
// Apple's names and signatures. The clipped gradient follows the light/dark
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
        let alpha: CGFloat = clear ? (dark ? 0.32 : 0.28) : (dark ? 0.72 : 0.62)
        // Keep the centre quiet for text. The existing shape renderer clips this
        // single gradient to the actual shape and applies inherited opacity.
        let colors = [
            NSColor(white: dark ? 0.55 : 1, alpha: alpha + 0.12),
            NSColor(white: dark ? 0.29 : 1, alpha: alpha),
            NSColor(white: dark ? 0.20 : 0.94, alpha: alpha - 0.06),
            NSColor(white: dark ? 0.34 : 1, alpha: alpha)
        ]
        var paint = NSColorBox(colors[1])
        paint.glassBlurPoints = clear ? 4 : 10
        paint.gradient = _GradientPaint(colors: colors, locations: [0, 0.14, 0.82, 1],
                                        start: .top, end: .bottom)
        shape.result = paint
    }
}

extension View {
    public func glassEffect(_ glass: Glass = .regular, in shape: some Shape = DefaultGlassEffectShape()) -> some View {
        if traceGlass { _stderr("LB_GLASS SwiftUI glassEffect kind=\(glass.kind) interactive=\(glass.isInteractive)\n") }
        let tint = glass.kind == 2 ? nil : glass.tintColor
        let edge = Color(white: 1, opacity: glass.kind == 2 ? 0 : 0.16)
        return self
            .background(tint?.opacity(0.4) ?? Color.clear, in: shape)
            .background(_GlassFillStyle(kind: glass.kind), in: shape)
            .overlay(shape.stroke(edge, lineWidth: 0.5))
    }
}
