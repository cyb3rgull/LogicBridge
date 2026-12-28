// LogicBridge SwiftUI: shape styles that wrap another style - a shadow and a blend mode. Logic's MASwiftUIControls
// names both wrapper types in the body types of its views (BeveledButtonBackground), so they have to exist under
// SwiftUI's names with SwiftUI's stored properties; without them the Swift runtime cannot build those body types
// and aborts (a Software Instrument track brings such views up).
//
// Resolve shadows with the style, then composite them in path order. Blend modes remain limited.
import Foundation
import AppKit
import CoreGraphics

public struct ShadowStyle: Equatable, @unchecked Sendable {
    internal var isInner: Bool
    internal var color: Color
    internal var radius: CGFloat
    internal var x: CGFloat
    internal var y: CGFloat

    public static func drop(color: Color = Color(.sRGBLinear, white: 0, opacity: 0.33), radius: CGFloat,
                            x: CGFloat = 0, y: CGFloat = 0) -> ShadowStyle {
        ShadowStyle(isInner: false, color: color, radius: radius, x: x, y: y)
    }

    public static func inner(color: Color = Color(.sRGBLinear, white: 0, opacity: 0.55), radius: CGFloat,
                             x: CGFloat = 0, y: CGFloat = 0) -> ShadowStyle {
        ShadowStyle(isInner: true, color: color, radius: radius, x: x, y: y)
    }

    public static func == (a: ShadowStyle, b: ShadowStyle) -> Bool {
        a.isInner == b.isInner && a.color == b.color && a.radius == b.radius && a.x == b.x && a.y == b.y
    }
}



@frozen
public struct _ShadowShapeStyle<Style: ShapeStyle>: ShapeStyle {
    public var style: Style
    public var shadowStyle: ShadowStyle
    @inlinable public init(style: Style, shadowStyle: ShadowStyle) {
        self.style = style
        self.shadowStyle = shadowStyle
    }
    public func _apply(to shape: inout _ShapeStyle_Shape) {
        style._apply(to: &shape)
        let ink = shadowStyle.color.provider.resolve(shape.environment).color
        shape.result?.shadows.append(_PathShadow(style: shadowStyle, ink: ink))
    }
}

@frozen
public struct _BlendModeShapeStyle<Style: ShapeStyle>: ShapeStyle {
    public var style: Style
    public var blendMode: BlendMode
    @inlinable public init(style: Style, blendMode: BlendMode) {
        self.style = style
        self.blendMode = blendMode
    }
    public func _apply(to shape: inout _ShapeStyle_Shape) {
        if blendMode != .normal {
            _unsupported("the blend mode of a shape style (ShapeStyle.blendMode): the style is drawn with normal blending")
        }
        style._apply(to: &shape)
    }
}

extension ShapeStyle {
    @inlinable public func shadow(_ style: ShadowStyle) -> some ShapeStyle {
        _ShadowShapeStyle(style: self, shadowStyle: style)
    }
    @inlinable public func blendMode(_ mode: BlendMode) -> some ShapeStyle {
        _BlendModeShapeStyle(style: self, blendMode: mode)
    }
}

// A bounded set of feathered path contours avoids allocating a bitmap per control.
internal struct _PathShadow {
    let style: ShadowStyle
    let ink: NSColor

    func draw(_ path: Path, _ dc: _DrawContext) {
        let opacity = ink.alphaComponent * dc.opacity
        guard opacity > 0, style.radius.isFinite, style.x.isFinite, style.y.isFinite else { return }
        let radius = min(64, max(0, style.radius))
        let bezier = path._bezier()
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        if style.isInner { bezier.addClip() }
        let shift = NSAffineTransform()
        shift.translateX(by: style.x, yBy: style.y)
        shift.concat()
        if path._isStroked {
            path._paint(ink.withAlphaComponent(opacity))
            return
        }
        let steps = min(6, max(1, Int(radius.rounded(.up)) + 1))
        if !style.isInner {
            ink.withAlphaComponent(opacity).setFill()
            bezier.fill()
        }
        if radius == 0 && !style.isInner { return }
        let width = max(radius * 1.5, max(abs(style.x), abs(style.y)))
        guard width > 0 else { return }
        ink.withAlphaComponent(opacity * 0.65 / CGFloat(steps)).setStroke()
        for i in 1...steps {
            bezier.lineWidth = 2 * width * CGFloat(i) / CGFloat(steps)
            bezier.stroke()
        }
    }
}
