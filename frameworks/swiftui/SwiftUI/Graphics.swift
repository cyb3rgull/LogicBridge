// LogicBridge SwiftUI — Graphics.swift
// Color, ShapeStyle, Font, Text, Image, Path and the basic shapes.
import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import AppKit

// MARK: - Resolved colour

@_silgen_name("LBMaterialFill")
private func _materialFill(_ x: Double, _ y: Double, _ w: Double, _ h: Double,
                           _ white: Double, _ strength: Double, _ opacity: Double, _ blurPoints: Double) -> Int32

internal struct NSColorBox {
    var materialWhite: CGFloat?
    var glassBlurPoints: Double?

    let color: NSColor
    /// Set when the paint is a gradient; `color` is then its first stop (used where only a colour can be drawn).
    var gradient: _GradientPaint?
    var shadows: [_PathShadow] = []
    /// CGBlendMode's number: how the paint is put on what is there (ShapeStyle.blendMode).
    var blend: Int32 = 0
    /// R562: draws with the paint's blend mode. (White with an inner shadow, multiplied, is how Logic darkens the edge of a card.)
    func blended(_ body: () -> Void) {
        guard blend != 0, let c = currentCanvasPort()?.takeUnretainedValue() else { body(); return }
        c.saveGState(); defer { c.restoreGState() }
        _setBlendMode(c, blend)
        body()
    }
    init(_ color: NSColor) { self.color = color }
    init(r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) { color = NSColor(srgbRed: r, green: g, blue: b, alpha: a) }
    static var separator: NSColorBox { NSColorBox(NSColor.separatorColor) }
    func nsColor(_ dc: _DrawContext) -> NSColor {
        dc.opacity >= 1 ? color : color.withAlphaComponent(color.alphaComponent * dc.opacity)
    }
    func fill(_ rect: CGRect, _ dc: _DrawContext) {
        if dc.opacity <= 0 { return }
        if materialWhite != nil || glassBlurPoints != nil {
            // Glass tints the filtered backdrop in a separate gradient pass.
            let sampled = _materialFill(Double(rect.origin.x), Double(rect.origin.y),
                                        Double(rect.size.width), Double(rect.size.height),
                                        Double(materialWhite ?? 0), glassBlurPoints == nil ? Double(color.alphaComponent) : 0,
                                        Double(dc.opacity), glassBlurPoints ?? 0) != 0
            if let radius = glassBlurPoints, traceGlass {
                _stderr("LB_GLASS SwiftUI glass radius=\(radius) backdrop=\(sampled ? 1 : 0)\n")
            }
            if sampled && gradient == nil { return }
        }
        if let gradient = gradient { gradient.draw(in: rect, dc); return }
        nsColor(dc).setFill()
        NSBezierPath(rect: rect).fill()
    }
    func blended(with mode: Int32) -> NSColorBox { var box = self; box.blend = mode; return box }
    func withOpacity(_ opacity: CGFloat) -> NSColorBox { NSColorBox(color.withAlphaComponent(color.alphaComponent * opacity)) }
}

// MARK: - Color

@usableFromInline
internal class AnyColorBox {
    func resolve(_ env: EnvironmentValues) -> NSColorBox { NSColorBox(NSColor.clear) }
    func isEqual(to other: AnyColorBox) -> Bool { self === other }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

internal final class _RGBColorBox: AnyColorBox {
    let r: Double, g: Double, b: Double, a: Double
    init(_ r: Double, _ g: Double, _ b: Double, _ a: Double) { self.r = r; self.g = g; self.b = b; self.a = a }
    override func resolve(_ env: EnvironmentValues) -> NSColorBox { NSColorBox(r: CGFloat(r), g: CGFloat(g), b: CGFloat(b), a: CGFloat(a)) }
    override func isEqual(to other: AnyColorBox) -> Bool {
        guard let o = other as? _RGBColorBox else { return false }
        return r == o.r && g == o.g && b == o.b && a == o.a
    }
    override func hash(into hasher: inout Hasher) { hasher.combine(r); hasher.combine(g); hasher.combine(b); hasher.combine(a) }
}

internal final class _SystemColorBox: AnyColorBox {
    enum Kind: Int { case primary, secondary, accent }
    let kind: Kind
    init(_ kind: Kind) { self.kind = kind }
    override func resolve(_ env: EnvironmentValues) -> NSColorBox {
        switch kind {
        case .primary: return NSColorBox(NSColor.labelColor)
        case .secondary: return NSColorBox(NSColor.secondaryLabelColor)
        case .accent: return env._accentColor?.provider.resolve(env) ?? NSColorBox(NSColor.controlAccentColor)
        }
    }
    override func isEqual(to other: AnyColorBox) -> Bool { (other as? _SystemColorBox)?.kind == kind }
    override func hash(into hasher: inout Hasher) { hasher.combine(kind.rawValue) }
}

internal final class _NSColorProviderBox: AnyColorBox {
    let color: NSColor
    init(_ color: NSColor) { self.color = color }
    override func resolve(_ env: EnvironmentValues) -> NSColorBox { NSColorBox(color) }
    override func isEqual(to other: AnyColorBox) -> Bool { (other as? _NSColorProviderBox).map { $0.color.isEqual(color) } ?? false }
    override func hash(into hasher: inout Hasher) { hasher.combine(color.hash) }
}

internal final class _OpacityColorBox: AnyColorBox {
    let base: AnyColorBox, opacity: Double
    init(_ base: AnyColorBox, _ opacity: Double) { self.base = base; self.opacity = opacity }
    override func resolve(_ env: EnvironmentValues) -> NSColorBox { base.resolve(env).withOpacity(CGFloat(opacity)) }
    override func isEqual(to other: AnyColorBox) -> Bool {
        guard let o = other as? _OpacityColorBox else { return false }
        return opacity == o.opacity && base.isEqual(to: o.base)
    }
    override func hash(into hasher: inout Hasher) { base.hash(into: &hasher); hasher.combine(opacity) }
}

@frozen
public struct Color: Hashable, View, ShapeStyle {
    @usableFromInline internal var provider: AnyColorBox
    internal init(box: AnyColorBox) { provider = box }

    public enum RGBColorSpace {
        case sRGB
        case sRGBLinear
        case displayP3
    }

    public init(_ colorSpace: RGBColorSpace = .sRGB, red: Double, green: Double, blue: Double, opacity: Double = 1) {
        // Wide-gamut and linear spaces are drawn as sRGB values here.
        provider = _RGBColorBox(red, green, blue, opacity)
    }
    public init(_ colorSpace: RGBColorSpace = .sRGB, white: Double, opacity: Double = 1) {
        provider = _RGBColorBox(white, white, white, opacity)
    }
    public init(hue: Double, saturation: Double, brightness: Double, opacity: Double = 1) {
        let h = (hue - hue.rounded(.down)) * 6, c = brightness * saturation
        let x = c * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1)), m = brightness - c
        let (r, g, b): (Double, Double, Double)
        switch Int(h) {
        case 0: (r, g, b) = (c, x, 0)
        case 1: (r, g, b) = (x, c, 0)
        case 2: (r, g, b) = (0, c, x)
        case 3: (r, g, b) = (0, x, c)
        case 4: (r, g, b) = (x, 0, c)
        default: (r, g, b) = (c, 0, x)
        }
        provider = _RGBColorBox(r + m, g + m, b + m, opacity)
    }
    public init(_ color: NSColor) { provider = _NSColorProviderBox(color) }
    public init(nsColor color: NSColor) { provider = _NSColorProviderBox(color) }

    public static let clear = Color(box: _RGBColorBox(0, 0, 0, 0))
    public static let black = Color(box: _RGBColorBox(0, 0, 0, 1))
    public static let white = Color(box: _RGBColorBox(1, 1, 1, 1))
    public static let gray = Color(box: _RGBColorBox(0.557, 0.557, 0.576, 1))
    public static let red = Color(box: _RGBColorBox(1, 0.231, 0.188, 1))
    public static let green = Color(box: _RGBColorBox(0.157, 0.804, 0.255, 1))
    public static let blue = Color(box: _RGBColorBox(0, 0.478, 1, 1))
    public static let orange = Color(box: _RGBColorBox(1, 0.584, 0, 1))
    public static let yellow = Color(box: _RGBColorBox(1, 0.8, 0, 1))
    public static let pink = Color(box: _RGBColorBox(1, 0.176, 0.333, 1))
    public static let purple = Color(box: _RGBColorBox(0.686, 0.322, 0.871, 1))
    public static let cyan = Color(box: _RGBColorBox(0.333, 0.745, 0.941, 1))
    public static let primary = Color(box: _SystemColorBox(.primary))
    public static let secondary = Color(box: _SystemColorBox(.secondary))
    public static var accentColor: Color { Color(box: _SystemColorBox(.accent)) }

    public func opacity(_ opacity: Double) -> Color { Color(box: _OpacityColorBox(provider, opacity)) }

    public static func == (lhs: Color, rhs: Color) -> Bool { lhs.provider === rhs.provider || lhs.provider.isEqual(to: rhs.provider) }
    public func hash(into hasher: inout Hasher) { provider.hash(into: &hasher) }

    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
    public func _apply(to shape: inout _ShapeStyle_Shape) { shape.result = provider.resolve(shape.environment) }
}

internal final class _FillElement: _Element {
    let color: NSColorBox
    init(_ color: NSColorBox) { self.color = color }
    override func paintsLike(_ other: _Element) -> Bool { (other as? _FillElement).map { color._paintsLike($0.color) } ?? false }
    override var isEven: Bool { color.gradient == nil }
    override func ink(_ below: CGRect) -> CGRect { _wider(_rect(0, 0, frame.size.width, frame.size.height), 1) }
    override func sizeThatFits(_ p: _Proposal) -> CGSize { CGSize(width: p.width ?? 10, height: p.height ?? 10) }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) { color.blended { color.fill(_rect(0, 0, frame.size.width, frame.size.height), dc) } }
}

extension Color: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { [_FillElement(provider.resolve(ctx.env))] }
}

// MARK: - ShapeStyle

/// What a style resolves to for a shape: this implementation draws solid colours.
public struct _ShapeStyle_Shape {
    internal var environment: EnvironmentValues
    internal var result: NSColorBox?
}

public protocol ShapeStyle {
    func _apply(to shape: inout _ShapeStyle_Shape)
    /// R526: the type a style resolves to (Color.Resolved for colours), as in Apple's interface.
    associatedtype Resolved: ShapeStyle = Never
}
extension Never: ShapeStyle {
    public func _apply(to shape: inout _ShapeStyle_Shape) {}
}

internal func _resolveStyle<S: ShapeStyle>(_ style: S, _ env: EnvironmentValues) -> NSColorBox? {
    var shape = _ShapeStyle_Shape(environment: env, result: nil)
    style._apply(to: &shape)
    if shape.result == nil { _unsupported("shape style \(S.self)") }
    return shape.result
}

@frozen
public struct ForegroundStyle: ShapeStyle {
    @inlinable public init() {}
    public func _apply(to shape: inout _ShapeStyle_Shape) {
        shape.result = (shape.environment._foregroundColor ?? .primary).provider.resolve(shape.environment)
    }
}

// MARK: - Font

@usableFromInline
internal class AnyFontBox {
    func resolve(_ env: EnvironmentValues) -> NSFont { NSFont.systemFont(ofSize: 13) }
    func isEqual(to other: AnyFontBox) -> Bool { self === other }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

internal final class _SystemFontBox: AnyFontBox {
    let size: CGFloat, weight: CGFloat, design: Font.Design, italic: Bool, fixedDigits: Bool
    init(size: CGFloat, weight: CGFloat, design: Font.Design, italic: Bool = false, fixedDigits: Bool = false) {
        self.fixedDigits = fixedDigits
        self.size = size; self.weight = weight; self.design = design; self.italic = italic
    }
    override func resolve(_ env: EnvironmentValues) -> NSFont {
        let base = weight == 0 ? NSFont.systemFont(ofSize: size) : NSFont.systemFont(ofSize: size, weight: weight)
        if design == .default { return base }
        // The system font in another design: the SF Mono, SF Pro Rounded and New York faces, by PostScript name.
        let face = weight < -0.3 ? "Light" : weight < 0.1 ? "Regular" : weight < 0.27 ? "Medium" : weight < 0.35 ? "Semibold" : weight < 0.5 ? "Bold" : "Heavy"
        let family = design == .monospaced ? "SFMono" : design == .rounded ? "SFProRounded" : "NewYork"
        if let font = NSFont(name: family + "-" + face, size: size) ?? NSFont(name: family + "-Regular", size: size) { return font }
        _unsupported("font design \(design) (the default system font is used)")
        return base
    }
    override func isEqual(to other: AnyFontBox) -> Bool {
        guard let o = other as? _SystemFontBox else { return false }
        return size == o.size && weight == o.weight && design == o.design && italic == o.italic && fixedDigits == o.fixedDigits
    }
    override func hash(into hasher: inout Hasher) { hasher.combine(size); hasher.combine(weight) }
}

internal final class _NamedFontBox: AnyFontBox {
    let name: String, size: CGFloat
    init(name: String, size: CGFloat) { self.name = name; self.size = size }
    override func resolve(_ env: EnvironmentValues) -> NSFont { NSFont(name: name, size: size) ?? NSFont.systemFont(ofSize: size) }
    override func isEqual(to other: AnyFontBox) -> Bool {
        guard let o = other as? _NamedFontBox else { return false }
        return name == o.name && size == o.size
    }
    override func hash(into hasher: inout Hasher) { hasher.combine(name); hasher.combine(size) }
}

@frozen
public struct Font: Hashable {
    @usableFromInline internal var provider: AnyFontBox
    internal init(box: AnyFontBox) { provider = box }

    @frozen
    public struct Weight: Hashable {
        @usableFromInline internal var value: CGFloat
        internal init(value: CGFloat) { self.value = value }
        public static let ultraLight = Weight(value: -0.8)
        public static let thin = Weight(value: -0.6)
        public static let light = Weight(value: -0.4)
        public static let regular = Weight(value: 0)
        public static let medium = Weight(value: 0.23)
        public static let semibold = Weight(value: 0.3)
        public static let bold = Weight(value: 0.4)
        public static let heavy = Weight(value: 0.56)
        public static let black = Weight(value: 0.62)
    }

    public enum Design: Hashable {
        case `default`
        case serif
        case rounded
        case monospaced
    }

    public enum TextStyle: CaseIterable {
        case largeTitle, title, title2, title3, headline, subheadline, body, callout, footnote, caption, caption2

        /// Point size and weight of the style on macOS at the default size.
        internal var _metrics: (CGFloat, Weight) {
            switch self {
            case .largeTitle: return (26, .regular)
            case .title: return (22, .regular)
            case .title2: return (17, .regular)
            case .title3: return (15, .regular)
            case .headline: return (13, .bold)
            case .subheadline: return (11, .regular)
            case .body: return (13, .regular)
            case .callout: return (12, .regular)
            case .footnote: return (10, .regular)
            case .caption: return (10, .regular)
            case .caption2: return (10, .medium)
            }
        }
    }

    public static func system(size: CGFloat, weight: Weight? = nil, design: Design? = nil) -> Font {
        Font(box: _SystemFontBox(size: size, weight: (weight ?? .regular).value, design: design ?? .default))
    }
    public static func system(size: CGFloat, weight: Weight = .regular, design: Design = .default) -> Font {
        Font(box: _SystemFontBox(size: size, weight: weight.value, design: design))
    }
    public static func system(_ style: TextStyle, design: Design? = nil, weight: Weight? = nil) -> Font {
        let (size, base) = style._metrics
        return Font(box: _SystemFontBox(size: size, weight: (weight ?? base).value, design: design ?? .default))
    }
    public static func system(_ style: TextStyle, design: Design = .default) -> Font {
        let (size, base) = style._metrics
        return Font(box: _SystemFontBox(size: size, weight: base.value, design: design))
    }
    public static func custom(_ name: String, size: CGFloat) -> Font { Font(box: _NamedFontBox(name: name, size: size)) }

    public static let largeTitle = Font.system(.largeTitle, design: .default)
    public static let title = Font.system(.title, design: .default)
    public static let title2 = Font.system(.title2, design: .default)
    public static let title3 = Font.system(.title3, design: .default)
    public static let headline = Font.system(.headline, design: .default)
    public static let subheadline = Font.system(.subheadline, design: .default)
    public static let body = Font.system(.body, design: .default)
    public static let callout = Font.system(.callout, design: .default)
    public static let footnote = Font.system(.footnote, design: .default)
    public static let caption = Font.system(.caption, design: .default)
    public static let caption2 = Font.system(.caption2, design: .default)

    public func weight(_ weight: Weight) -> Font {
        if let system = provider as? _SystemFontBox {
            return Font(box: _SystemFontBox(size: system.size, weight: weight.value, design: system.design, italic: system.italic, fixedDigits: system.fixedDigits))
        }
        return self
    }
    public func bold() -> Font { weight(.bold) }

    public static func == (lhs: Font, rhs: Font) -> Bool { lhs.provider === rhs.provider || lhs.provider.isEqual(to: rhs.provider) }
    public func hash(into hasher: inout Hasher) { provider.hash(into: &hasher) }
}

// MARK: - LocalizedStringKey

public protocol _FormatSpecifiable: Equatable {
    associatedtype _Arg: CVarArg
    var _arg: _Arg { get }
    var _specifier: String { get }
}
extension Int: _FormatSpecifiable {
    public var _arg: Int64 { Int64(self) }
    public var _specifier: String { "%lld" }
}
extension Double: _FormatSpecifiable {
    public var _arg: Double { self }
    public var _specifier: String { "%lf" }
}

@frozen
public struct LocalizedStringKey: Equatable, ExpressibleByStringInterpolation {
    @usableFromInline internal var key: String
    @usableFromInline internal var hasFormatting: Bool = false
    private var arguments: [FormatArgument]

    public init(_ value: String) {
        key = value
        arguments = []
    }
    public init(stringLiteral value: String) {
        key = value
        arguments = []
    }
    public init(stringInterpolation: StringInterpolation) {
        key = stringInterpolation.key
        arguments = stringInterpolation.arguments
        hasFormatting = true
    }

    @usableFromInline
    internal struct FormatArgument: Equatable {
        let value: CVarArg
        var image: Image? = nil
        @usableFromInline static func == (lhs: FormatArgument, rhs: FormatArgument) -> Bool {
            lhs.image == rhs.image && String(describing: lhs.value) == String(describing: rhs.value)
        }
    }

    public struct StringInterpolation: StringInterpolationProtocol {
        @usableFromInline internal var key: String = ""
        @usableFromInline internal var arguments: [FormatArgument] = []
        public init(literalCapacity: Int, interpolationCount: Int) {}
        public mutating func appendLiteral(_ literal: String) {
            key += literal.replacingOccurrences(of: "%", with: "%%")
        }
        public mutating func appendInterpolation(_ string: String) {
            key += "%@"
            arguments.append(FormatArgument(value: string as NSString))
        }
        public mutating func appendInterpolation<T: _FormatSpecifiable>(_ value: T) {
            key += value._specifier
            arguments.append(FormatArgument(value: value._arg))
        }
        public mutating func appendInterpolation<T: _FormatSpecifiable>(_ value: T, specifier: String) {
            key += specifier
            arguments.append(FormatArgument(value: value._arg))
        }
    }

    public static func == (lhs: LocalizedStringKey, rhs: LocalizedStringKey) -> Bool {
        lhs.key == rhs.key && lhs.hasFormatting == rhs.hasFormatting && lhs.arguments == rhs.arguments
    }

    // Pass unique tokens through the localized format so positional specifiers
    // can reorder, omit or repeat image arguments without exposing markup.
    fileprivate func inlineRuns(table: String?, bundle: Bundle?) -> [(String, Image?)]? {
        guard arguments.contains(where: { $0.image != nil }) else { return nil }
        let format = (bundle ?? Bundle.main).localizedString(forKey: key, value: key, table: table)
        let token = UUID().uuidString
        var values: [CVarArg] = []
        for (index, arg) in arguments.enumerated() {
            if arg.image != nil { values.append((token + String(index) + token) as NSString) }
            else { values.append(arg.value) }
        }
        let parts = String(format: format, arguments: values).components(separatedBy: token)
        var runs: [(String, Image?)] = []
        for (offset, part) in parts.enumerated() {
            if offset % 2 == 1, let index = Int(part), arguments.indices.contains(index),
               let image = arguments[index].image { runs.append(("", image)) }
            else if !part.isEmpty { runs.append((part, nil)) }
        }
        return runs
    }

    internal func _resolve(table: String?, bundle: Bundle?) -> String {
        let format = (bundle ?? Bundle.main).localizedString(forKey: key, value: key, table: table)
        if !hasFormatting { return format }
        return String(format: format, arguments: arguments.map { $0.value })
    }
}

// MARK: - Text

@usableFromInline
internal class AnyTextStorage {
    func resolve(_ env: EnvironmentValues) -> String { "" }
    func isEqual(to other: AnyTextStorage) -> Bool { self === other }
}

internal final class _LocalizedTextStorage: AnyTextStorage {
    let key: LocalizedStringKey, table: String?, bundle: Bundle?
    init(key: LocalizedStringKey, table: String?, bundle: Bundle?) { self.key = key; self.table = table; self.bundle = bundle }
    override func resolve(_ env: EnvironmentValues) -> String { key._resolve(table: table, bundle: bundle) }
    override func isEqual(to other: AnyTextStorage) -> Bool {
        guard let o = other as? _LocalizedTextStorage else { return false }
        return key == o.key && table == o.table && bundle === o.bundle
    }
}

@usableFromInline
internal class AnyTextModifier {
    func isEqual(to other: AnyTextModifier) -> Bool { self === other }
}

@frozen
public struct Text: Equatable, View {
    @usableFromInline
    @frozen
    internal enum Storage: Equatable {
        case verbatim(String)
        case anyTextStorage(AnyTextStorage)

        @usableFromInline static func == (lhs: Storage, rhs: Storage) -> Bool {
            switch (lhs, rhs) {
            case let (.verbatim(a), .verbatim(b)): return a == b
            case let (.anyTextStorage(a), .anyTextStorage(b)): return a === b || a.isEqual(to: b)
            default: return false
            }
        }
    }

    @usableFromInline
    @frozen
    internal enum Modifier: Equatable {
        case color(Color?)
        case font(Font?)
        case italic
        case weight(Font.Weight?)
        case kerning(CGFloat)
        case tracking(CGFloat)
        case baseline(CGFloat)
        case rounded
        case anyTextModifier(AnyTextModifier)

        @usableFromInline static func == (lhs: Modifier, rhs: Modifier) -> Bool {
            switch (lhs, rhs) {
            case let (.color(a), .color(b)): return a == b
            case let (.font(a), .font(b)): return a == b
            case (.italic, .italic), (.rounded, .rounded): return true
            case let (.weight(a), .weight(b)): return a == b
            case let (.kerning(a), .kerning(b)): return a == b
            case let (.tracking(a), .tracking(b)): return a == b
            case let (.baseline(a), .baseline(b)): return a == b
            case let (.anyTextModifier(a), .anyTextModifier(b)): return a === b || a.isEqual(to: b)
            default: return false
            }
        }
    }

    @usableFromInline internal var storage: Storage
    @usableFromInline internal var modifiers: [Modifier] = [Modifier]()

    @inlinable public init(verbatim content: String) { storage = .verbatim(content) }
    public init<S: StringProtocol>(_ content: S) { storage = .verbatim(String(content)) }
    public init(_ key: LocalizedStringKey, tableName: String? = nil, bundle: Bundle? = nil, comment: StaticString? = nil) {
        storage = .anyTextStorage(_LocalizedTextStorage(key: key, table: tableName, bundle: bundle))
    }

    private func adding(_ modifier: Modifier) -> Text { var copy = self; copy.modifiers.append(modifier); return copy }
    public func foregroundColor(_ color: Color?) -> Text { adding(.color(color)) }
    public func font(_ font: Font?) -> Text { adding(.font(font)) }
    public func fontWeight(_ weight: Font.Weight?) -> Text { adding(.weight(weight)) }
    public func bold() -> Text { adding(.weight(.bold)) }
    public func italic() -> Text { adding(.italic) }
    public func kerning(_ kerning: CGFloat) -> Text { adding(.kerning(kerning)) }
    public func tracking(_ tracking: CGFloat) -> Text { adding(.tracking(tracking)) }
    public func baselineOffset(_ baselineOffset: CGFloat) -> Text { adding(.baseline(baselineOffset)) }

    public static func == (lhs: Text, rhs: Text) -> Bool { lhs.storage == rhs.storage && lhs.modifiers == rhs.modifiers }

    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }

    internal func _string(_ env: EnvironmentValues) -> String {
        switch storage {
        case .verbatim(let s): return s
        case .anyTextStorage(let s): return s.resolve(env)
        }
    }

    internal func _attributed(_ env: EnvironmentValues, host: _Host? = nil) -> NSAttributedString {
        var font = env._font
        var color = env._foregroundColor
        var weight: Font.Weight?
        var kerning: CGFloat? = env._inheritedKern
        for modifier in modifiers {
            switch modifier {
            case .color(let c): color = c ?? color
            case .font(let f): font = f ?? font
            case .weight(let w): weight = w
            case .kerning(let k), .tracking(let k): kerning = k
            case .italic: _unsupported("italic text (drawn upright)")
            case .baseline, .rounded, .anyTextModifier: break
            }
        }
        var resolved = font ?? Font.body
        if let weight = weight { resolved = resolved.weight(weight) }
        let paragraph = NSMutableParagraphStyle()
        if env.lineLimit == 1 {
            switch env.truncationMode {
            case .head: paragraph.lineBreakMode = .byTruncatingHead
            case .middle: paragraph.lineBreakMode = .byTruncatingMiddle
            case .tail: paragraph.lineBreakMode = .byTruncatingTail
            }
        }
        switch env._multilineTextAlignment {
        case .leading: paragraph.alignment = .left
        case .center: paragraph.alignment = .center
        case .trailing: paragraph.alignment = .right
        }
        // R526: AppKit can answer a font request with nil (no matching face installed) although the API is
        // annotated nonnull; a null value in the attribute dictionary traps in CFAttributedStringCreate.
        var attributes: [NSAttributedString.Key: Any] = [NSAttributedString.Key(rawValue: NSParagraphStyleAttributeName): paragraph]
        let fontObject = host?.textFont(resolved, env) ?? resolved.provider.resolve(env)
        if !_lbIsNull(fontObject) { attributes[NSAttributedString.Key(rawValue: NSFontAttributeName)] = fontObject }
        let colorObject = (color ?? Color.primary).provider.resolve(env).color
        if !_lbIsNull(colorObject) { attributes[NSAttributedString.Key(rawValue: NSForegroundColorAttributeName)] = colorObject }
        if let kerning = kerning { attributes[NSAttributedString.Key(rawValue: NSKernAttributeName)] = kerning }
        let value = _string(env)
        guard let system = resolved.provider as? _SystemFontBox, system.fixedDigits else {
            return NSAttributedString(string: value, attributes: attributes)
        }
        // Keep units, signs and labels in the original face. NSRange indexes UTF-16.
        let result = NSMutableAttributedString(string: value, attributes: attributes)
        let mono = resolved._monospaced()
        let digits = host?.textFont(mono, env) ?? mono.provider.resolve(env)
        if _lbIsNull(digits) { return result }
        var start: Int?
        for (i, code) in value.utf16.enumerated() {
            if code >= 48 && code <= 57 {
                if start == nil { start = i }
            } else if let from = start {
                result.addAttribute(NSAttributedString.Key(rawValue: NSFontAttributeName), value: digits,
                                    range: NSRange(location: from, length: i - from))
                start = nil
            }
        }
        if let from = start {
            result.addAttribute(NSAttributedString.Key(rawValue: NSFontAttributeName), value: digits,
                                range: NSRange(location: from, length: value.utf16.count - from))
        }
        return result
    }
}

/// The last element of a text, for its measurements.
internal final class _LabelSlot { var last: _TextElement? }

internal final class _TextElement: _Element {
    let string: NSAttributedString
    private var faded: (opacity: CGFloat, text: NSAttributedString)?
    private var ideal: CGSize?
    // Nested stacks probe minimum, maximum and assigned widths repeatedly.
    // The attributed string is fixed for this element's lifetime. Keep exact
    // widths so a fractional change at a line break is never rounded away.
    private var constrained: [CGFloat: CGSize] = [:]
    internal let limit: Int?   // internal for the R532 layout trace (R526Trace.swift)
    private var lineHeight: CGFloat?
    /// R577, minimumScaleFactor(_:): a text that would be shortened is drawn smaller first, down to this factor. The same text at the sizes
    /// already tried (in steps of 1 %).
    private let least: Int
    private var smaller: [Int: _TextElement] = [:]
    init(_ string: NSAttributedString, lineLimit: Int? = nil, leastScale: CGFloat = 1) {
        self.string = string
        self.limit = lineLimit.map { max(1, $0) }
        self.least = leastScale.isFinite ? max(1, min(100, Int((leastScale * 100).rounded(.up)))) : 100
    }
    private func at(_ percent: Int) -> _TextElement {
        if percent >= 100 { return self }
        if let known = smaller[percent] { return known }
        let factor = CGFloat(percent) / 100, result = NSMutableAttributedString(attributedString: string)
        let fontKey = NSAttributedString.Key(rawValue: NSFontAttributeName), kernKey = NSAttributedString.Key(rawValue: NSKernAttributeName)
        var start = 0
        while start < string.length {
            var range = NSRange(location: start, length: 1)
            if let font = string.attribute(fontKey, at: start, effectiveRange: &range) as? NSFont {
                let size = font.pointSize * factor
                result.addAttribute(fontKey, value: NSFont(name: font.fontName, size: size) ?? NSFont.systemFont(ofSize: size), range: range)
            }
            start = max(start + 1, range.location + range.length)
        }
        start = 0
        while start < string.length {
            var range = NSRange(location: start, length: 1)
            if let kern = string.attribute(kernKey, at: start, effectiveRange: &range) as? CGFloat { result.addAttribute(kernKey, value: kern * factor, range: range) }
            start = max(start + 1, range.location + range.length)
        }
        let made = _TextElement(result, lineLimit: limit)
        smaller[percent] = made
        return made
    }
    /// Whether nothing of the text is left out in this room.
    private func whole(_ p: _Proposal) -> Bool {
        let natural = measure(width: nil), width = p.width ?? .infinity
        if limit == 1 && natural.width > width { return false }
        let size = width < natural.width ? measure(width: max(width, 1)) : natural
        if size.width > width.rounded(.up) { return false }
        let lines = limit.map { CGFloat($0) * firstLineHeight(natural) } ?? .infinity
        return size.height <= min(lines, (p.height ?? .infinity).rounded(.up))
    }
    /// The same text with lines exactly as high as its font, one element for each: AppKit rounds the parts of a line up, SwiftUI does not. Two
    /// lines of 15 points take 36 points there and 38 here; in a button of 36 points (Studio Piano's menu) the second line was left out.
    /// Only for a text whose rounded lines do not fit the height.
    private var rows: [_TextElement] = [], rowsWidth: CGFloat = -1, drop: CGFloat = 0
    private func split(_ width: CGFloat) -> [_TextElement] {
        if rowsWidth == width { return rows }
        rowsWidth = width; rows = []
        var made: [_TextElement] = []
        func add(_ from: Int, _ to: Int) -> Bool {
            guard let part = string.attributedSubstring(from: NSRange(location: from, length: to - from)) else { return false }
            let row = _TextElement(part, lineLimit: 1)
            guard row.measure(width: nil).width <= width.rounded(.up) else { return false }
            made.append(row)
            return true
        }
        let units = Array(string.string.utf16)
        var start = 0
        while start < units.count {
            let end = units[start...].firstIndex { $0 == 10 || $0 == 13 || $0 == 0x2028 || $0 == 0x2029 } ?? units.count
            // As many words as fit; a word that is wider than the line, or an empty line, ends the attempt.
            while start < end {
                var stop = end
                while !add(start, stop) {
                    guard let space = units[start..<stop].lastIndex(of: 32), space > start else { return [] }
                    stop = space
                }
                start = stop
                while start < end && units[start] == 32 { start += 1 }
            }
            start = end + 1
        }
        if !made.isEmpty && !units.isEmpty && !zip(units, units.dropFirst()).contains(where: { $0 == 10 && $1 == 10 }) { rows = made }
        return rows
    }
    private var rowHeight: CGFloat { edges.ascent + edges.descent }
    private func tight(_ p: _Proposal) -> [_TextElement]? {
        guard low(p), rowHeight > 0, let height = p.height else { return nil }
        let rows = split(max(p.width ?? .infinity, 1))
        guard rows.count > 1, rows.count <= limit ?? Int.max, (CGFloat(rows.count) * rowHeight).rounded(.down) <= height else { return nil }
        return rows
    }
    /// Whether the height alone may ask for another form of this text.
    private func low(_ p: _Proposal) -> Bool {
        guard limit != 1, let height = p.height, height.isFinite, height > 0 else { return false }
        return height >= 1.5 * (edges.ascent + edges.descent)
    }
    /// The text as large as it fits.
    private func fitted(_ p: _Proposal) -> _TextElement {
        if least >= 100 || whole(p) || tight(p) != nil { return self }
        var low = least, high = 100   // (low: the size taken, high: known not to fit)
        while high - low > 1 {
            let middle = (low + high) / 2
            if at(middle).whole(p) { low = middle } else { high = middle }
        }
        return at(low)
    }
    // Transfer only numeric measurements, never the old element, drawing
    // attributes, geometry, gestures or bindings. Compare exact UTF-16 as
    // canonically equivalent strings can have different glyph sequences.
    func takeMeasurements(from old: _TextElement) -> Bool {
        guard limit == old.limit, least == old.least, string.isEqual(old.string),
              string.string.utf16.elementsEqual(old.string.string.utf16) else { return false }
        ideal = old.ideal
        constrained = old.constrained
        lineHeight = old.lineHeight
        smaller = old.smaller
        return true
    }
    /// The baselines: the largest ascender (descender) of the fonts below (above) the edge.
    private lazy var edges: (ascent: CGFloat, descent: CGFloat) = {
        var ascent: CGFloat = 0, descent: CGFloat = 0, start = 0
        let key = NSAttributedString.Key(rawValue: NSFontAttributeName)
        while start < string.length {
            var range = NSRange(location: start, length: 1)
            if let font = string.attribute(key, at: start, effectiveRange: &range) as? NSFont { ascent = max(ascent, font.ascender); descent = max(descent, -font.descender) }
            start = max(start + 1, range.location + range.length)
        }
        return (ascent, descent)
    }()
    override func guide(_ key: AlignmentKey, in size: CGSize) -> CGFloat? {
        guard key._isVertical, edges.ascent > 0 else { return nil }
        let text = fitted(_Proposal(size))
        if text !== self { return text.guide(key, in: size) }
        switch key._index {
        case 3: return min(size.height, edges.ascent.rounded())
        case 4:
            // From above in a single line, so that both baselines are one.
            let line = (edges.ascent + edges.descent).rounded(.up)
            return size.height < line * 1.6 ? min(size.height, edges.ascent.rounded()) : size.height - edges.descent.rounded()
        default: return nil
        }
    }
    private func firstLineHeight(_ natural: CGSize) -> CGFloat {
        if let height = lineHeight { return height }
        let plain = string.string
        if let first = plain.first, plain.contains(where: { $0.isNewline }) {
            let prefix = string.attributedSubstring(from: NSRange(location: 0, length: String(first).utf16.count))
            lineHeight = prefix?.boundingRect(with: CGSize(width: 100000, height: 100000),
                                             options: [.usesLineFragmentOrigin, .usesFontLeading]).size.height.rounded(.up)
        }
        let height = max(1, lineHeight ?? natural.height)
        lineHeight = height
        return height
    }

    private func measure(width: CGFloat?) -> CGSize {
        if width == nil, let ideal = ideal { return ideal }
        if let width = width, let cached = constrained[width] { return cached }
        let limit = CGSize(width: width ?? 100000, height: 100000)
        let box = string.boundingRect(with: limit, options: [.usesLineFragmentOrigin, .usesFontLeading])
        let size = CGSize(width: box.size.width.rounded(.up), height: box.size.height.rounded(.up))
        if let width = width {
            if constrained.count >= 16 { constrained.removeAll(keepingCapacity: true) }
            constrained[width] = size
        } else { ideal = size }
        return size
    }
    override func paintsLike(_ other: _Element) -> Bool {
        guard let o = other as? _TextElement else { return false }
        return least == o.least && (string === o.string || string.isEqual(o.string))
    }
    override func ink(_ below: CGRect) -> CGRect { _wider(_rect(0, 0, frame.size.width, frame.size.height), 12) }
    override func sizeThatFits(_ p: _Proposal) -> CGSize {
        let text = fitted(p)
        if text !== self { return text.sizeThatFits(p) }
        if low(p), !whole(p), let rows = tight(p) {
            return CGSize(width: rows.reduce(0) { max($0, $1.measure(width: nil).width) }, height: min(p.height ?? .infinity, (CGFloat(rows.count) * rowHeight).rounded(.up)))
        }
        let natural = measure(width: nil)
        let narrowed = (p.width ?? .infinity) < natural.width
        let width = max(p.width ?? natural.width, 1)
        let size = narrowed ? measure(width: width) : natural
        guard limit != nil || (p.height ?? .infinity) < size.height else { return size }
        // A finite height can hold only complete lines. Use the same AppKit
        // metrics as drawing, including leading. Retain at least one line.
        let line = firstLineHeight(natural)
        let capacity = max(1, ((p.height ?? .infinity) / line).rounded(.down))
        let allowed = min(capacity, limit.map { CGFloat($0) } ?? .infinity) * line
        if size.height > allowed || (limit == 1 && narrowed) {
            return CGSize(width: narrowed ? width : size.width, height: min(size.height, allowed))
        }
        return size
    }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        guard dc.opacity > 0, dc.shows(ink(_noInk)) else { return }
        let form = fitted(_Proposal(frame.size))
        if form !== self { form.frame = frame; form.draw(dc); return }
        let room = _Proposal(frame.size)
        if low(room), !whole(room), let rows = tight(room) {
            for (i, row) in rows.enumerated() {
                row.frame = _rect(0, 0, frame.size.width, row.measure(width: nil).height)
                row.drop = (CGFloat(i) * rowHeight * 2).rounded() / 2
                row.draw(dc)
            }
            return
        }
        let text: NSAttributedString
        if dc.opacity >= 1 { text = string }
        else if let cached = faded, cached.opacity == dc.opacity { text = cached.text }
        else {
            // Derive from the immutable source so nested opacity never accumulates across draws.
            let result = NSMutableAttributedString(attributedString: string)
            let key = NSAttributedString.Key(rawValue: NSForegroundColorAttributeName)
            var start = 0
            while start < string.length {
                var range = NSRange(location: start, length: 1)
                let paint = string.attribute(key, at: start, effectiveRange: &range) as? NSColor ?? NSColor.labelColor
                result.addAttribute(key, value: paint.withAlphaComponent(paint.alphaComponent * dc.opacity), range: range)
                start = max(start + 1, range.location + range.length)
            }
            faded = (dc.opacity, result)
            text = result
        }
        text.draw(with: _rect(0, drop, frame.size.width, frame.size.height), options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
    }
}

extension Text: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        guard case .anyTextStorage(let storage) = storage,
              let localized = storage as? _LocalizedTextStorage,
              let runs = localized.key.inlineRuns(table: localized.table, bundle: localized.bundle) else {
            let host = ctx.host
            let label = _TextElement(_attributed(ctx.env, host: host), lineLimit: ctx.env.lineLimit, leastScale: ctx.env.minimumScaleFactor)
            if host.resolving, _activeNode != nil {
                let slot = host.slot(ctx.path.appending(-7301)) { _LabelSlot() }
                if let old = slot.last, label.takeMeasurements(from: old) { host.traceWork("reuse text metrics") }
                slot.last = label
            }
            return [label]
        }
        var context = ctx
        for modifier in modifiers {
            switch modifier {
            case .font(let font): if let font = font { context.env._font = font }
            case .color(let color): if let color = color { context.env._foregroundColor = color }
            default: break
            }
        }
        let points = context.host.textFont(context.env._font ?? Font.body, context.env).pointSize
        var items: [_Element] = []
        for (part, image) in runs {
            if let image = image {
                guard let element = image._resolve(context).first as? _ImageElement else { continue }
                if let box = image.provider as? _ImageBox, case .system = box.source {
                    element.inlineHeight = points
                }
                items.append(element)
            } else {
                var text = self
                text.storage = .verbatim(part)
                items.append(_TextElement(text._attributed(ctx.env, host: ctx.host), lineLimit: ctx.env.lineLimit, leastScale: ctx.env.minimumScaleFactor))
            }
        }
        if items.count <= 1 { return items }
        return [_StackElement(children: items, axis: .horizontal, spacing: 0, crossAlignment: 0.5)]
    }
}

@frozen
public enum TextAlignment: Hashable, CaseIterable {
    case leading, center, trailing
}

// MARK: - Image

@usableFromInline
internal class AnyImageProviderBox {
    func isEqual(to other: AnyImageProviderBox) -> Bool { self === other }
}

/// Images by name and bundle. A view that is resolved again asks for its images again; looking through a bundle takes
/// far longer than drawing them, and the same image tells that nothing has changed.
internal enum _NamedImages {
    private static var known: [ObjectIdentifier: [String: NSImage]] = [:]
    static func image(_ name: String, _ bundle: Bundle) -> NSImage? {
        guard Thread.isMainThread else { return bundle.image(forResource: name) ?? NSImage(named: name) }
        let id = ObjectIdentifier(bundle)   // bundles stay for the life of the process
        if let found = known[id]?[name] { return found }
        guard let image = bundle.image(forResource: name) ?? NSImage(named: name) else { return nil }
        if (known[id]?.count ?? 0) > 1000 { known[id] = nil }
        known[id, default: [:]][name] = image
        return image
    }
}

internal final class _ImageBox: AnyImageProviderBox {
    enum Source: Equatable {
        case named(String, Bundle?)
        case system(String)
        case nsImage(NSImage)
    }
    let source: Source
    var resizable = false
    var template: Bool?
    init(_ source: Source) { self.source = source }
    func copy(_ change: (_ImageBox) -> Void) -> _ImageBox {
        let c = _ImageBox(source); c.resizable = resizable; c.template = template; change(c); return c
    }
    override func isEqual(to other: AnyImageProviderBox) -> Bool {
        guard let o = other as? _ImageBox else { return false }
        return source == o.source && resizable == o.resizable && template == o.template
    }
    private var loaded = false
    private var cached: NSImage?
    var image: NSImage? {
        if loaded { return cached }
        loaded = true
        switch source {
        case .named(let name, let bundle):
            cached = _NamedImages.image(name, bundle ?? Bundle.main)
            if cached == nil { _unsupported("image \"\(name)\" was not found (asset catalogs are not read yet)") }
        case .system(let name):
            // AppKit substitutes free artwork for SF Symbols it knows and reports the names it has none for.
            cached = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        case .nsImage(let image):
            cached = image
        }
        return cached
    }
}

@frozen
public struct Image: Equatable, View {
    @usableFromInline internal var provider: AnyImageProviderBox
    internal init(box: AnyImageProviderBox) { provider = box }

    public init(_ name: String, bundle: Bundle? = nil) { provider = _ImageBox(.named(name, bundle)) }
    public init(systemName: String) { provider = _ImageBox(.system(systemName)) }
    public init(nsImage: NSImage) { provider = _ImageBox(.nsImage(nsImage)) }

    public enum ResizingMode {
        case tile
        case stretch
    }
    public enum TemplateRenderingMode {
        case template
        case original
    }

    private func changed(_ change: (_ImageBox) -> Void) -> Image {
        guard let box = provider as? _ImageBox else { return self }
        return Image(box: box.copy(change))
    }
    public func resizable(capInsets: EdgeInsets = EdgeInsets(), resizingMode: ResizingMode = .stretch) -> Image {
        changed { $0.resizable = true }
    }
    public func renderingMode(_ renderingMode: TemplateRenderingMode?) -> Image {
        changed { $0.template = renderingMode.map { $0 == .template } }
    }
    public func symbolRenderingMode(_ mode: SymbolRenderingMode?) -> Image { self }

    public static func == (lhs: Image, rhs: Image) -> Bool { lhs.provider === rhs.provider || lhs.provider.isEqual(to: rhs.provider) }

    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}

public struct SymbolRenderingMode {
    internal var raw: Int
    public static let monochrome = SymbolRenderingMode(raw: 0)
    public static let multicolor = SymbolRenderingMode(raw: 1)
    public static let hierarchical = SymbolRenderingMode(raw: 2)
    public static let palette = SymbolRenderingMode(raw: 3)
}

// System symbols opened by SwiftUI are private to the host. Client-supplied
// and named images remain mutable and do not participate. AppKit masks at
// the intrinsic image size, then draws into the destination at its own scale.
internal final class _SymbolPaint {
    @_HostLink var host: _Host?
    let image: NSImage
    private var last: (CGFloat, CGFloat, CGFloat, CGFloat, Bool)?
    private var raster: NSImage?

    init(_ image: NSImage, host: _Host) { self.image = image; self.host = host }

    func tinted(_ color: NSColor) -> NSImage? {
        guard let rgb = color.usingColorSpaceName("NSCalibratedRGBColorSpace") else {
            return _tintedSymbol(image, color)
        }
        let current = (rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent, _Appearance.isDarkNow)
        if let last = last, current == last, let raster = raster {
            host?.traceWork("reuse symbol tint")
            return raster
        }
        let result = _tintedSymbol(image, color)
        last = current
        raster = result
        return result
    }
}

private func _tintedSymbol(_ image: NSImage, _ color: NSColor) -> NSImage? {
    let selector = NSSelectorFromString("_imageByApplyingTintColor:")
    guard image.responds(to: selector) else { return nil }
    return image.perform(selector, with: color)?.takeUnretainedValue() as? NSImage
}

internal final class _ImageElement: _Element {
    let image: NSImage?
    let resizable: Bool
    let fallback: CGSize
    let tint: NSColor?
    var inlineHeight: CGFloat?
    private var tinted: NSImage?
    var symbolPaint: _SymbolPaint?
    var sign: (paint: _SymbolPaint, color: NSColor)?   // what stands in the filled shape, in its own colour
    init(image: NSImage?, resizable: Bool, fallback: CGSize, tint: NSColor?) {
        self.image = image; self.resizable = resizable; self.fallback = fallback; self.tint = tint
    }
    override func paintsLike(_ other: _Element) -> Bool {
        guard let o = other as? _ImageElement else { return false }
        if sign?.paint !== o.sign?.paint || (sign != nil && !sign!.color.isEqual(o.sign!.color)) { return false }
        return image === o.image && symbolPaint === o.symbolPaint && resizable == o.resizable && inlineHeight == o.inlineHeight
            && (tint === o.tint || (tint != nil && o.tint != nil && tint!.isEqual(o.tint!)))
    }
    override func ink(_ below: CGRect) -> CGRect { _wider(_rect(0, 0, frame.size.width, frame.size.height), 2) }
    override func sizeThatFits(_ p: _Proposal) -> CGSize {
        let natural = image?.size ?? fallback
        if let height = inlineHeight, natural.height > 0 {
            return CGSize(width: natural.width * height / natural.height, height: height)
        }
        return resizable ? CGSize(width: p.width ?? natural.width, height: p.height ?? natural.height) : natural
    }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        guard let image = image, dc.opacity > 0, dc.shows(ink(_noInk)) else { return }
        if let tint = tint {
            if let paint = symbolPaint { tinted = paint.tinted(tint) }
            else if tinted == nil { tinted = _tintedSymbol(image, tint) }
        }
        for part in [tinted ?? image, sign.flatMap { $0.paint.tinted($0.color) }] {
            part?.draw(in: _rect(0, 0, frame.size.width, frame.size.height), from: _rect(0, 0, 0, 0), operation: .sourceOver,
                       fraction: dc.opacity, respectFlipped: true, hints: nil)
        }
    }
}

private func _symbolPaint(_ name: String, _ symbol: @autoclosure () -> NSImage?, _ host: _Host) -> _SymbolPaint? {
    if let known = host.symbolPaints[name] { return known }
    guard let symbol = symbol(), symbol.size.width <= 128, symbol.size.height <= 128 else { return nil }
    let made = _SymbolPaint(symbol, host: host)
    if host.symbolPaints.count >= 48 { host.symbolPaints.removeAll(keepingCapacity: true) }
    host.symbolPaints[name] = made
    return made
}

/// A system symbol for a font of another size than 13 points (R574); every other picture stays as it is.
private func _sized(_ image: NSImage?, _ points: CGFloat) -> NSImage? {
    guard points != 13, points > 0, let image = image else { return image }
    // (macOS 11 methods; the headers this is built with are older)
    let make = NSSelectorFromString("configurationWithPointSize:weight:"), apply = NSSelectorFromString("imageWithSymbolConfiguration:")
    guard image.responds(to: apply), let kind: AnyClass = NSClassFromString("NSImageSymbolConfiguration"), let method = class_getClassMethod(kind, make) else { return image }
    typealias Make = @convention(c) (AnyClass, Selector, CGFloat, CGFloat) -> Unmanaged<AnyObject>?
    guard let configuration = unsafeBitCast(method_getImplementation(method), to: Make.self)(kind, make, points, 0)?.takeUnretainedValue() else { return image }
    return image.perform(apply, with: configuration)?.takeUnretainedValue() as? NSImage ?? image
}

internal enum _SymbolVariantsKey: EnvironmentKey { static var defaultValue: SymbolVariants { .none } }
extension EnvironmentValues {
    public var symbolVariants: SymbolVariants {
        get { self[_SymbolVariantsKey.self] }
        set { self[_SymbolVariantsKey.self] = newValue }
    }
}

/// R587: the symbol a name stands for under `symbolVariant(_:)`: "2" in `.circle.fill` is "2.circle.fill". A variant there is no symbol for leaves the name.
private func _symbolName(_ name: String, _ variants: SymbolVariants) -> String {
    if variants == .none { return name }
    var parts = name.split(separator: ".").map(String.init)
    var filled = variants.contains(.fill)
    if parts.count > 1, parts.last == "fill" { parts.removeLast(); filled = true }
    var shape: String? = variants.contains(.circle) ? "circle" : variants.contains(.square) ? "square" : variants.contains(.rectangle) ? "rectangle" : nil
    if let last = parts.last, parts.count > 1, ["circle", "square", "rectangle"].contains(last) { shape = nil }
    let slash = variants.contains(.slash) && !parts.contains("slash")
    let base = parts.joined(separator: ".")
    let known = NSSelectorFromString("_lbHasSystemSymbol:")
    guard let method = class_getClassMethod(NSImage.self, known) else { return name }
    typealias Known = @convention(c) (AnyClass, Selector, NSString) -> ObjCBool
    let has = unsafeBitCast(method_getImplementation(method), to: Known.self)
    for (s, f, l) in [(shape, filled, slash), (shape, false, slash), (nil, filled, slash), (shape, filled, false), (nil, filled, false)] {
        let candidate = base + (l ? ".slash" : "") + (s.map { "." + $0 } ?? "") + (f ? ".fill" : "")
        if has(NSImage.self, known, candidate as NSString).boolValue { return candidate }
    }
    return name
}

extension Image: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        guard var box = provider as? _ImageBox else { return [] }
        if case .system(let name) = box.source, ctx.env.symbolVariants != .none {
            let shown = _symbolName(name, ctx.env.symbolVariants)
            if shown != name { let other = _ImageBox(.system(shown)); other.resizable = box.resizable; other.template = box.template; box = other }
        }
        // A symbol that cannot be drawn still takes the space of a glyph of the current font.
        // R574: a symbol is as large as the font around it asks for, as on macOS. Before, each had the size for 13 points.
        var fallback = _zeroSize, points: CGFloat = 13, key = ""
        if case .system = box.source {
            let size = ctx.host.textFont(ctx.env._font ?? Font.body, ctx.env).pointSize
            fallback = CGSize(width: size * 1.2, height: size * 1.2)
            points = size * (ctx.env.imageScale == .small ? 0.8 : ctx.env.imageScale == .large ? 1.3 : 1)
            if points != 13 { key = "@\(points)" }
        }
        let own = _sized(box.image, points)
        var paint: _SymbolPaint?
        if case .system(let name) = box.source, ctx.host.resolving {
            paint = _symbolPaint(name + key, own, ctx.host)
        }
        let image = paint?.image ?? own
        // (R565: ".original" leaves a symbol the colours it has of its own; one without any keeps the foreground's. Logic's "more" button of the Stem Splitter was black.)
        let isTemplate = fallback.width > 0 ? (box.template != false || box.image?.isTemplate != false) : (box.template ?? (image?.isTemplate == true))
        let tint = isTemplate ? (ctx.env._foregroundColor ?? .primary).provider.resolve(ctx.env).color : nil
        let element = _ImageElement(image: image, resizable: box.resizable, fallback: fallback, tint: tint)
        element.symbolPaint = paint
        // With two foreground styles a sign in a filled shape has the first, the shape around it the second (a clear one leaves the sign alone).
        if let tint = tint, let second = ctx.env._secondForeground, case .system(let name) = box.source, name.hasSuffix(".circle.fill") || name.hasSuffix(".square.fill"),
           let sign = _symbolPaint(name + "#inside" + key, _sized(NSImage(systemSymbolName: name + "#inside", accessibilityDescription: nil), points), ctx.host) {
            let shape = _ImageElement(image: image, resizable: box.resizable, fallback: fallback, tint: second.provider.resolve(ctx.env).color)
            shape.symbolPaint = _symbolPaint(name + "#shape" + key, own, ctx.host); shape.sign = (sign, tint)
            return [shape]
        }
        return [element]
    }
}

/// R526: true for an Objective-C object reference that is actually null (a nonnull-annotated API that returned nil).
@inline(never) internal func _lbIsNull(_ object: AnyObject) -> Bool {
    unsafeBitCast(object, to: Optional<AnyObject>.self) == nil
}
