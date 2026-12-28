// LogicBridge SwiftUI — Controls.swift
// Button and Toggle with their styles.
import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import AppKit

// MARK: - Clickable element

internal final class _ButtonElement: _InteractiveElement {
    let child: _Element
    let action: () -> Void
    let enabled: Bool
    let checked: Bool
    init(_ child: _Element, path: _Path, enabled: Bool = true, checked: Bool = false, action: @escaping () -> Void) {
        self.enabled = enabled
        self.checked = checked
        self.child = child
        self.action = action
        super.init()
        self.path = path
    }
    override var children: [_Element] { [child] }
    override func sizeThatFits(_ p: _Proposal) -> CGSize { child.sizeThatFits(p) }
    override func place(in rect: CGRect) {
        frame = rect
        child.place(in: _rect(0, 0, rect.size.width, rect.size.height))
    }
    override var preferredSpacing: CGFloat? { child.preferredSpacing }
    override func hit(_ point: CGPoint) -> _InteractiveElement? {
        if let inner = super.hit(point) { return inner }
        return _rect(0, 0, frame.size.width, frame.size.height)._contains(point) ? self : nil
    }
    override func accepts(clickCount: Int, modifiers: EventModifiers) -> Bool { enabled }
    override func mouseUp(_ host: _Host, inside: Bool) { if enabled && inside { action() } }
}

/// The label of a control as its style sees it: resolves to the elements of the label the client gave.
internal struct _LabelSource {
    let resolve: (_Context) -> [_Element]
}

// MARK: - Button styles

public struct ButtonRole: Equatable {
    internal var raw: Int
    public static let destructive = ButtonRole(raw: 1)
    public static let cancel = ButtonRole(raw: 4)
}

public struct ButtonStyleConfiguration {
    public struct Label: View {
        internal let source: _LabelSource
        public typealias Body = Never
        public var body: Never { _primitiveBody(Self.self) }
    }
    public let role: ButtonRole?
    public let label: Label
    public let isPressed: Bool
}
extension ButtonStyleConfiguration.Label: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { source.resolve(ctx) }
}

public struct PrimitiveButtonStyleConfiguration {
    public struct Label: View {
        internal let source: _LabelSource
        public typealias Body = Never
        public var body: Never { _primitiveBody(Self.self) }
    }
    public let role: ButtonRole?
    public let label: Label
    internal let action: () -> Void
    public func trigger() { action() }
}
extension PrimitiveButtonStyleConfiguration.Label: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { source.resolve(ctx) }
}

public protocol ButtonStyle {
    associatedtype Body: View
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
    typealias Configuration = ButtonStyleConfiguration
}

public protocol PrimitiveButtonStyle {
    associatedtype Body: View
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
    typealias Configuration = PrimitiveButtonStyleConfiguration
}

/// A button style as the environment carries it. `isPressed` is supplied by the button; the result is not yet clickable.
internal struct _AnyButtonStyle: Equatable {
    /// The style, to tell whether two of these are the same (without it they never are).
    var style: Any? = nil
    static func == (a: _AnyButtonStyle, b: _AnyButtonStyle) -> Bool {
        guard let x = a.style, let y = b.style else { return false }
        return a.primitive == b.primitive && _Same.anyValue(x, y)
    }
    /// (label, role, isPressed, action, context) -> (elements, handlesTrigger)
    let make: (_LabelSource, ButtonRole?, Bool, @escaping () -> Void, _Context) -> [_Element]
    /// Primitive styles decide themselves what triggers the action; other styles get the standard click behaviour.
    let primitive: Bool
}

internal struct _ButtonStyleModifier<S: ButtonStyle>: ViewModifier, _PrimitiveModifier {
    let style: S
    typealias Body = Never
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        var inner = ctx
        let style = self.style
        inner.env._buttonStyle = _AnyButtonStyle(style: style, make: { label, role, pressed, _, ctx in
            _resolveView(style.makeBody(configuration: ButtonStyleConfiguration(role: role, label: .init(source: label), isPressed: pressed)), ctx)
        }, primitive: false)
        return content(inner)
    }
}

internal struct _PrimitiveButtonStyleModifier<S: PrimitiveButtonStyle>: ViewModifier, _PrimitiveModifier {
    let style: S
    typealias Body = Never
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        var inner = ctx
        let style = self.style
        if style is PlainButtonStyle {
            inner.env._buttonStyle = _AnyButtonStyle(style: style, make: { label, _, pressed, _, ctx in
                let elements = label.resolve(ctx)
                return pressed ? elements.map { _OpacityElement($0, 0.6) } : elements
            }, primitive: false)
        } else if style is DefaultButtonStyle || style is BorderedButtonStyle {
            inner.env._buttonStyle = nil
        } else if style is BorderedProminentButtonStyle {
            inner.env._buttonStyle = _prominentButtonStyle()
        } else {
            inner.env._buttonStyle = _AnyButtonStyle(style: style, make: { label, role, _, action, ctx in
                _resolveView(style.makeBody(configuration: PrimitiveButtonStyleConfiguration(role: role, label: .init(source: label), action: action)), ctx)
            }, primitive: true)
        }
        return content(inner)
    }
}

extension View {
    public func buttonStyle<S: ButtonStyle>(_ style: S) -> some View { modifier(_ButtonStyleModifier(style: style)) }
    public func buttonStyle<S: PrimitiveButtonStyle>(_ style: S) -> some View { modifier(_PrimitiveButtonStyleModifier(style: style)) }
}

public struct PlainButtonStyle: PrimitiveButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { configuration.label }
}

public struct DefaultButtonStyle: PrimitiveButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { configuration.label }
}

public struct BorderlessButtonStyle: PrimitiveButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { configuration.label }
}

/// The look of a standard macOS push button in the light and the dark appearance.
internal final class _PushButtonBezelElement: _Element {
    let pressed: Bool
    init(pressed: Bool) { self.pressed = pressed }
    override func sizeThatFits(_ p: _Proposal) -> CGSize { CGSize(width: p.width ?? 10, height: p.height ?? 10) }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        let bounds = _rect(0.5, 0.5, max(0, frame.size.width - 1), max(0, frame.size.height - 1))
        let path = NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5)
        // Dark appearance: a mid-grey bezel that lightens when pressed, as macOS draws push buttons in Dark Mode.
        let dark = _Appearance.isDarkNow
        NSColorBox(dark ? NSColor(white: pressed ? 0.47 : 0.36, alpha: 1) : NSColor(white: pressed ? 0.86 : 1, alpha: 1)).nsColor(dc).setFill()
        path.fill()
        NSColorBox(dark ? NSColor(white: 0, alpha: 0.35) : NSColor(white: 0, alpha: 0.2)).nsColor(dc).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

// MARK: - Button

/// Whether the button here is the one Return presses.
internal struct _DefaultActionKey: EnvironmentKey { static var defaultValue: Bool { false } }

public struct Button<Label: View>: View {
    internal var action: () -> Void
    internal var label: Label
    internal var role: ButtonRole?

    public init(action: @escaping () -> Void, @ViewBuilder label: () -> Label) {
        self.action = action
        self.label = label()
    }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension Button where Label == Text {
    public init(_ titleKey: LocalizedStringKey, action: @escaping () -> Void) {
        self.init(action: action) { Text(titleKey) }
    }
    public init<S: StringProtocol>(_ title: S, action: @escaping () -> Void) {
        self.init(action: action) { Text(title) }
    }
}
extension Button: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        let label = self.label
        let source = _LabelSource { _resolveView(label, $0.child(0)) }
        let pressed = ctx.host.pressed == ctx.path
        let enabled = ctx.env._isEnabled
        let action: () -> Void = enabled ? self.action : {}
        var inner = ctx.child(1)
        inner.stackAxis = nil
        if let style = ctx.env._buttonStyle ?? (ctx.env[_DefaultActionKey.self] && enabled ? _prominentButtonStyle() : nil) { // (the button Return presses is blue)
            let elements = style.make(source, role, pressed, action, inner)
            if style.primitive { return elements }
            return [_ButtonElement(_single(elements), path: ctx.path, enabled: enabled, action: action)]
        }
        // The standard push button.
        var labelCtx = inner
        if labelCtx.env._foregroundColor == nil { labelCtx.env._foregroundColor = Color(NSColor.controlTextColor) }
        let content = _PaddingElement(_single(source.resolve(labelCtx)), EdgeInsets(top: 3, leading: 12, bottom: 3, trailing: 12))
        let bezel = _LayeredElement(primary: content, secondary: _PushButtonBezelElement(pressed: pressed), inFront: false, alignment: .center)
        return [_ButtonElement(enabled ? bezel : _OpacityElement(bezel, 0.5), path: ctx.path, enabled: enabled, action: action)]
    }
}

// MARK: - Toggle

public struct ToggleStyleConfiguration {
    public struct Label: View {
        internal let source: _LabelSource
        public typealias Body = Never
        public var body: Never { _primitiveBody(Self.self) }
    }
    public let label: Label
    @Binding public var isOn: Bool
    public var isMixed: Bool
}
extension ToggleStyleConfiguration.Label: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { source.resolve(ctx) }
}

public protocol ToggleStyle {
    associatedtype Body: View
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
    typealias Configuration = ToggleStyleConfiguration
}

internal struct _AnyToggleStyle {
    let make: (_LabelSource, Binding<Bool>, _Context) -> [_Element]
}

internal struct _ToggleStyleModifier<S: ToggleStyle>: ViewModifier, _PrimitiveModifier {
    let style: S
    typealias Body = Never
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        var inner = ctx
        let style = self.style
        inner.env._toggleStyle = _AnyToggleStyle(make: { label, isOn, ctx in
            _resolveView(style.makeBody(configuration: ToggleStyleConfiguration(label: .init(source: label), isOn: isOn, isMixed: false)), ctx)
        })
        return content(inner)
    }
}

extension View {
    public func toggleStyle<S: ToggleStyle>(_ style: S) -> some View { modifier(_ToggleStyleModifier(style: style)) }
}

/// The standard macOS checkbox, light or dark.
internal final class _CheckboxElement: _Element {
    let isOn: Bool
    let accent: NSColorBox
    init(isOn: Bool, accent: NSColorBox) { self.isOn = isOn; self.accent = accent }
    override func sizeThatFits(_ p: _Proposal) -> CGSize { CGSize(width: 14, height: 14) }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        let box = NSBezierPath(roundedRect: _rect(0.5, 0.5, 13, 13), xRadius: 3, yRadius: 3)
        if isOn {
            accent.nsColor(dc).setFill()
            box.fill()
            let check = NSBezierPath()
            check.move(to: CGPoint(x: 3.5, y: 7.2))
            check.line(to: CGPoint(x: 6, y: 9.8))
            check.line(to: CGPoint(x: 10.5, y: 4.2))
            check.lineWidth = 1.6
            NSColorBox(NSColor.white).nsColor(dc).setStroke()
            check.stroke()
        } else {
            let dark = _Appearance.isDarkNow
            NSColorBox(dark ? NSColor(white: 1, alpha: 0.12) : NSColor.white).nsColor(dc).setFill()
            box.fill()
            NSColorBox(dark ? NSColor(white: 1, alpha: 0.25) : NSColor(white: 0, alpha: 0.25)).nsColor(dc).setStroke()
            box.lineWidth = 1
            box.stroke()
        }
    }
}

public struct Toggle<Label: View>: View {
    internal var isOn: Binding<Bool>
    internal var label: Label

    public init(isOn: Binding<Bool>, @ViewBuilder label: () -> Label) {
        self.isOn = isOn
        self.label = label()
    }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension Toggle where Label == Text {
    public init(_ titleKey: LocalizedStringKey, isOn: Binding<Bool>) {
        self.init(isOn: isOn) { Text(titleKey) }
    }
    public init<S: StringProtocol>(_ title: S, isOn: Binding<Bool>) {
        self.init(isOn: isOn) { Text(title) }
    }
}
extension Toggle: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        let label = self.label
        let isOn = self.isOn
        let source = _LabelSource { _resolveView(label, $0.child(0)) }
        let inner = ctx.child(1)
        if let style = ctx.env._toggleStyle {
            // A custom style builds its own controls (usually a Button that flips `configuration.isOn`).
            return style.make(source, isOn, inner)
        }
        let configuration = ToggleStyleConfiguration(label: .init(source: source), isOn: isOn, isMixed: false)
        return _PlatformToggle(configuration: configuration, usesSwitch: false, tint: nil)._resolve(ctx)
    }
}

// The standard macOS style resolves to a checkbox outside menus. Native
// menu items receive the checked state independently of the indicator.
public struct DefaultToggleStyle: ToggleStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        _PlatformToggle(configuration: configuration, usesSwitch: false, tint: nil)
    }
}
public struct CheckboxToggleStyle: ToggleStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        _PlatformToggle(configuration: configuration, usesSwitch: false, tint: nil)
    }
}
public struct SwitchToggleStyle: ToggleStyle {
    private let tint: Color?
    public init() { tint = nil }
    public init(tint: Color) { self.tint = tint }
    public func makeBody(configuration: Configuration) -> some View {
        _PlatformToggle(configuration: configuration, usesSwitch: true, tint: tint)
    }
}
extension ToggleStyle where Self == DefaultToggleStyle {
    public static var automatic: Self { Self() }
}
extension ToggleStyle where Self == CheckboxToggleStyle {
    public static var checkbox: Self { Self() }
}
extension ToggleStyle where Self == SwitchToggleStyle {
    public static var `switch`: Self { Self() }
}

// Resolve directly instead of constructing a Toggle that inherits the same
// style again. Labels may contain other controls with their own styles.
private struct _PlatformToggle: View, _PrimitiveView {
    let configuration: ToggleStyleConfiguration
    let usesSwitch: Bool
    let tint: Color?
    typealias Body = Never
    var body: Never { _primitiveBody(Self.self) }
    func _resolve(_ ctx: _Context) -> [_Element] {
        let binding = configuration.$isOn
        let checked = binding.wrappedValue
        let enabled = ctx.env.isEnabled
        let accent = (tint ?? Color.accentColor).provider.resolve(ctx.env)
        let indicator: _Element
        if usesSwitch {
            indicator = _SwitchElement(isOn: checked, accent: accent, size: ctx.env._controlSize)
        } else {
            indicator = _CheckboxElement(isOn: checked, accent: accent)
        }
        var inner = ctx.child(1)
        inner.stackAxis = .horizontal
        let label = configuration.label.source.resolve(inner)
        let children = usesSwitch ? label + [indicator] : [indicator] + label
        let row = _StackElement(children: children, axis: .horizontal, spacing: 6, crossAlignment: 0.5)
        let displayed: _Element = enabled ? row : _OpacityElement(row, 0.5)
        return [_ButtonElement(displayed, path: ctx.path, enabled: enabled, checked: checked) {
            if enabled { binding.wrappedValue.toggle() }
        }]
    }
}

private final class _SwitchElement: _Element {
    let isOn: Bool
    let accent: NSColorBox
    let height: CGFloat
    init(isOn: Bool, accent: NSColorBox, size: ControlSize) {
        self.isOn = isOn
        self.accent = accent
        switch size {
        case .mini: height = 12
        case .small: height = 14
        case .regular: height = 18
        case .large: height = 22
        case .extraLarge: height = 26
        }
    }
    override func sizeThatFits(_ proposal: _Proposal) -> CGSize {
        CGSize(width: height * 1.75, height: height)
    }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        let w = frame.size.width, h = frame.size.height
        guard w >= h && h > 4 else { return }
        let track = isOn ? accent : NSColorBox(NSColor.secondaryLabelColor).withOpacity(0.55)
        track.nsColor(dc).setFill()
        NSBezierPath(roundedRect: _rect(0, 0, w, h), xRadius: h / 2, yRadius: h / 2).fill()
        let d = h - 4
        NSColorBox(.white).nsColor(dc).setFill()
        NSBezierPath(roundedRect: _rect(isOn ? w - d - 2 : 2, 2, d, d), xRadius: d / 2, yRadius: d / 2).fill()
    }
}
