// LogicBridge SwiftUI — R526Controls.swift
// R526: controls, containers, data-flow and value API Logic Pro 13 imports (TextEditor, Form, Stepper, AppStorage,
// Binding collections, keyframes, shader libraries ...). Behaviour follows the existing siblings in Inputs.swift,
// Controls.swift and Batch13*.swift; what cannot be done here is reported once via _unsupported.
import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import AppKit
import Combine

// MARK: - Attributed string scope

extension AttributeScopes.SwiftUIAttributes {
    public enum FontAttribute: AttributedStringKey {
        public typealias Value = Font
        public static let name = "SwiftUI.Font"
    }
}
extension Font: @unchecked Sendable {}

// MARK: - AppStorage

/// The UserDefaults key a view reads, and the hosts that show it (they are invalidated when the value is written here).
internal final class _AppStorageRegistry {
    static let shared = _AppStorageRegistry()
    private var hosts: [String: [_WeakHost]] = [:]
    struct _WeakHost { @_HostLink var host: _Host?; init(host: _Host) { self.host = host } }
    func register(_ key: String, _ host: _Host) {
        var list = (hosts[key] ?? []).filter { $0.host != nil }
        if !list.contains(where: { $0.host === host }) { list.append(_WeakHost(host: host)) }
        hosts[key] = list
    }
    func changed(_ key: String) {
        guard pthread_main_np() != 0 else { DispatchQueue.main.async { self.changed(key) }; return } // (the table and the hosts are the main thread's)
        for entry in hosts[key] ?? [] { entry.host?.invalidate() }
    }
}

@usableFromInline
internal final class _AppStorageBox<Value> {
    let key: String
    let store: UserDefaults
    let defaultValue: Value
    let read: (UserDefaults, String) -> Value?
    let write: (UserDefaults, String, Value) -> Void
    init(key: String, store: UserDefaults, defaultValue: Value, read: @escaping (UserDefaults, String) -> Value?,
         write: @escaping (UserDefaults, String, Value) -> Void) {
        self.key = key; self.store = store; self.defaultValue = defaultValue; self.read = read; self.write = write
    }
    var value: Value {
        get { read(store, key) ?? defaultValue }
        set {
            write(store, key, newValue)
            _AppStorageRegistry.shared.changed(key)
        }
    }
}

@frozen
@propertyWrapper
public struct AppStorage<Value>: DynamicProperty {
    @usableFromInline internal var box: _AppStorageBox<Value>
    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value == Bool {
        box = _AppStorageBox(key: key, store: store ?? UserDefaults.standard, defaultValue: wrappedValue,
                             read: { store, key in store.object(forKey: key) == nil ? nil : store.bool(forKey: key) },
                             write: { store, key, value in store.set(value, forKey: key) })
    }
    public var wrappedValue: Value {
        get { box.value }
        nonmutating set { box.value = newValue }
    }
    public var projectedValue: Binding<Value> {
        let box = self.box
        return Binding(get: { box.value }, set: { box.value = $0 })
    }
}
extension AppStorage: _InstallableProperty {
    static func _install(at pointer: UnsafeMutableRawPointer, _ ctx: _Context) {
        let storage = pointer.assumingMemoryBound(to: AppStorage<Value>.self).pointee
        _AppStorageRegistry.shared.register(storage.box.key, ctx.host)
    }
}

// MARK: - Buttons and toggles

extension ButtonRole {
    public static var confirm: ButtonRole { ButtonRole(raw: 5) }
}

/// A toggle drawn as a push button that stays highlighted while on.
public struct ButtonToggleStyle: ToggleStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        _ButtonToggleBody(label: configuration.label, isOn: configuration.$isOn)
    }
}
extension ToggleStyle where Self == ButtonToggleStyle {
    public static var button: ButtonToggleStyle { ButtonToggleStyle() }
}
internal struct _ButtonToggleBody: View, _PrimitiveView {
    let label: ToggleStyleConfiguration.Label
    let isOn: Binding<Bool>
    typealias Body = Never
    var body: Never { _primitiveBody(Self.self) }
    func _resolve(_ ctx: _Context) -> [_Element] {
        let isOn = self.isOn
        let on = isOn.wrappedValue
        var labelCtx = ctx.child(0)
        if labelCtx.env._foregroundColor == nil {
            labelCtx.env._foregroundColor = Color(on ? NSColor.white : NSColor.controlTextColor)
        }
        let content = _PaddingElement(_single(label.source.resolve(labelCtx)), EdgeInsets(top: 3, leading: 10, bottom: 3, trailing: 10))
        let accent = (ctx.env._accentColor?.provider.resolve(ctx.env)) ?? NSColorBox(NSColor.controlAccentColor)
        let bezel: _Element = on ? _RoundedFillElement(accent, radius: 5) : _PushButtonBezelElement(pressed: ctx.host.pressed == ctx.path)
        let layered = _LayeredElement(primary: content, secondary: bezel, inFront: false, alignment: .center)
        let enabled = ctx.env._isEnabled
        return [_ButtonElement(enabled ? layered : _OpacityElement(layered, 0.5), path: ctx.path, enabled: enabled, checked: on) {
            isOn.wrappedValue.toggle()
        }]
    }
}
internal final class _RoundedFillElement: _Element {
    let color: NSColorBox
    let radius: CGFloat
    init(_ color: NSColorBox, radius: CGFloat) { self.color = color; self.radius = radius }
    override func sizeThatFits(_ p: _Proposal) -> CGSize { CGSize(width: p.width ?? 10, height: p.height ?? 10) }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        color.nsColor(dc).setFill()
        NSBezierPath(roundedRect: _rect(0, 0, frame.size.width, frame.size.height), xRadius: radius, yRadius: radius).fill()
    }
}

// MARK: - Text input

extension TextField {
    public init(text: Binding<String>, prompt: Text? = nil, @ViewBuilder label: () -> Label) {
        self.label = label()
        self.text = text
        self.prompt = prompt?._string(EnvironmentValues())
        self.onEditingChanged = { _ in }
        self.onCommit = {}
    }
}
extension TextField where Label == Text {
    public init(_ titleKey: LocalizedStringKey, text: Binding<String>, prompt: Text?) {
        label = Text(titleKey)
        self.text = text
        self.prompt = prompt?._string(EnvironmentValues()) ?? titleKey._resolve(table: nil, bundle: nil)
        onEditingChanged = { _ in }
        onCommit = {}
    }
    public init<S: StringProtocol>(_ title: S, text: Binding<String>, selection: Binding<TextSelection?>, prompt: Text? = nil, axis: Axis? = nil) {
        label = Text(title)
        self.text = text
        self.prompt = prompt?._string(EnvironmentValues()) ?? String(title)
        onEditingChanged = { _ in }
        onCommit = {}
        _unsupported("TextField selection binding (the selection is not reported)")
        if axis == .vertical { _unsupported("TextField(axis: .vertical) (shown as a single-line field)") }
    }
}

public struct TextSelection: Equatable {
    internal var range: Range<String.Index>
    public init(range: Range<String.Index>) { self.range = range }
    public init(insertionPoint: String.Index) { range = insertionPoint..<insertionPoint }
    public var isInsertion: Bool { range.isEmpty }
}

/// The NSTextView/NSScrollView messages TextEditor sends. The SDK shim does not declare these classes; every message
/// is sent only after respondsToSelector: says the installed AppKit implements it.
@objc internal protocol _LBTextViewMessages {
    @objc(setString:) func lbSetString(_ string: NSString)
    @objc(string) func lbString() -> NSString
    @objc(setFont:) func lbSetFont(_ font: NSFont)
    @objc(setEditable:) func lbSetEditable(_ flag: Bool)
    @objc(setRichText:) func lbSetRichText(_ flag: Bool)
    @objc(setDocumentView:) func lbSetDocumentView(_ view: NSView)
    @objc(setHasVerticalScroller:) func lbSetHasVerticalScroller(_ flag: Bool)
}
internal func _lbSend(_ object: NSObject, _ selector: String, _ body: (_LBTextViewMessages) -> Void) {
    guard object.responds(to: NSSelectorFromString(selector)) else { return }
    body(unsafeBitCast(object, to: _LBTextViewMessages.self))
}

/// Connects an AppKit NSTextView (looked up at run time) to a String binding.
internal final class _TextEditorBridge: NSObject {
    let container: NSView
    let textView: NSView?
    var text: Binding<String>?
    var observer: NSObjectProtocol?
    override init() {
        func make(_ name: String) -> NSView? {
            // NSObject.Type.init() sends +alloc/-init to the class found at run time (R526 v1 sent +new through
            // -performSelector: on the class object, which crashed in the installed libobjc).
            guard let cls = NSClassFromString(name) as? NSView.Type else { return nil }
            let view = (cls as NSObject.Type).init() as? NSView
            view?.frame = _rect(0, 0, 200, 100)
            return view
        }
        let text = make("NSTextView")
        textView = text
        if let text = text, let scroll = make("NSScrollView"), scroll.responds(to: NSSelectorFromString("setDocumentView:")) {
            _lbSend(scroll, "setHasVerticalScroller:") { $0.lbSetHasVerticalScroller(true) }
            _lbSend(scroll, "setDocumentView:") { $0.lbSetDocumentView(text) }
            container = scroll
        } else {
            container = text ?? NSView(frame: _rect(0, 0, 200, 100))
        }
        super.init()
        if text == nil { _unsupported("TextEditor (NSTextView is not available; an empty area is shown)") }
        if let text = text {
            _lbSend(text, "setRichText:") { $0.lbSetRichText(false) }
            observer = NotificationCenter.default.addObserver(forName: NSNotification.Name("NSTextDidChangeNotification"), object: text, queue: nil) { [weak self] _ in
                guard let self = self, let value = self.currentString() else { return }
                if self.text?.wrappedValue != value { self.text?.wrappedValue = value }
            }
        }
    }
    deinit {
        if let observer = observer { NotificationCenter.default.removeObserver(observer) }
        container.removeFromSuperview()
    }
    func currentString() -> String? {
        guard let view = textView, view.responds(to: NSSelectorFromString("string")) else { return nil }
        return unsafeBitCast(view, to: _LBTextViewMessages.self).lbString() as String
    }
    func update(_ value: String, font: NSFont, editable: Bool) {
        guard let view = textView else { return }
        if currentString() != value { _lbSend(view, "setString:") { $0.lbSetString(value as NSString) } }
        _lbSend(view, "setFont:") { $0.lbSetFont(font) }
        _lbSend(view, "setEditable:") { $0.lbSetEditable(editable) }
    }
}

public struct TextEditor: View {
    internal var text: Binding<String>
    public init(text: Binding<String>) { self.text = text }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension TextEditor: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        let bridge: _TextEditorBridge = ctx.host.slot(ctx.path) { _TextEditorBridge() }
        bridge.text = text
        bridge.update(text.wrappedValue, font: ctx.host.textFont(ctx.env._font ?? Font.body, ctx.env), editable: ctx.env._isEnabled)
        return [_PlatformElement(view: bridge.container) { p in
            CGSize(width: p.width ?? 200, height: p.height ?? 100)
        }]
    }
}

// MARK: - Form

public struct FormStyleConfiguration {
    public struct Content: View {
        internal let source: _LabelSource
        public typealias Body = Never
        public var body: Never { _primitiveBody(Self.self) }
    }
    public let content: FormStyleConfiguration.Content
}
extension FormStyleConfiguration.Content: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { source.resolve(ctx) }
}
public protocol FormStyle {
    associatedtype Body: View
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
    typealias Configuration = FormStyleConfiguration
}
internal enum _FormKind { case columns, grouped }
internal struct _FormKindKey: EnvironmentKey {
    static var defaultValue: _FormKind? { nil }
}
internal struct _AnyFormStyle {
    let make: (FormStyleConfiguration, _Context) -> [_Element]
}
internal struct _FormStyleKey: EnvironmentKey {
    static var defaultValue: _AnyFormStyle? { nil }
}

/// Sections with their rows in rounded boxes.
public struct GroupedFormStyle: FormStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { _FormBody(content: configuration.content, kind: .grouped) }
}
/// Rows one under another, labels leading.
public struct ColumnsFormStyle: FormStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { _FormBody(content: configuration.content, kind: .columns) }
}
public struct AutomaticFormStyle: FormStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { _FormBody(content: configuration.content, kind: .columns) }
}
extension FormStyle where Self == GroupedFormStyle {
    public static var grouped: GroupedFormStyle { GroupedFormStyle() }
}
extension FormStyle where Self == ColumnsFormStyle {
    public static var columns: ColumnsFormStyle { ColumnsFormStyle() }
}
extension FormStyle where Self == AutomaticFormStyle {
    public static var automatic: AutomaticFormStyle { AutomaticFormStyle() }
}

internal struct _FormBody: View, _PrimitiveView {
    let content: FormStyleConfiguration.Content
    let kind: _FormKind
    typealias Body = Never
    var body: Never { _primitiveBody(Self.self) }
    func _resolve(_ ctx: _Context) -> [_Element] {
        var inner = ctx.child(0)
        inner.stackAxis = .vertical
        inner.env[_FormKindKey.self] = kind
        let rows = content.source.resolve(inner)
        let stack = _StackElement(children: rows, axis: .vertical, spacing: kind == .grouped ? 14 : 8, crossAlignment: 0, owner: ctx.host)
        let inset: CGFloat = kind == .grouped ? 16 : 10
        return [_PaddingElement(stack, EdgeInsets(top: inset, leading: inset * 1.25, bottom: inset, trailing: inset * 1.25))]
    }
}

public struct Form<Content: View>: View {
    internal var content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension Form: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        let content = self.content
        let configuration = FormStyleConfiguration(content: .init(source: _LabelSource { _resolveView(content, $0.child(0)) }))
        if let style = ctx.env[_FormStyleKey.self] { return style.make(configuration, ctx.child(1)) }
        return _FormBody(content: configuration.content, kind: .columns)._resolve(ctx.child(1))
    }
}
internal struct _FormStyleModifier<S: FormStyle>: ViewModifier, _PrimitiveModifier {
    let style: S
    typealias Body = Never
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        var inner = ctx
        let style = self.style
        inner.env[_FormStyleKey.self] = _AnyFormStyle(make: { configuration, ctx in
            _resolveView(style.makeBody(configuration: configuration), ctx)
        })
        return content(inner)
    }
}
extension View {
    public func formStyle<S: FormStyle>(_ style: S) -> some View { modifier(_FormStyleModifier(style: style)) }
}

/// A Section in a grouped Form: secondary header text, the rows in a rounded box with separators, footer below.
internal func _groupedSection(header: [_Element], rows: [_Element], footer: [_Element], host: _Host) -> _Element {
    var parts: [_Element] = []
    if !header.isEmpty { parts.append(_PaddingElement(_single(header), EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))) }
    if !rows.isEmpty {
        var boxed: [_Element] = []
        for (i, row) in rows.enumerated() {
            if i > 0 { boxed.append(_SeparatorLineElement()) }
            boxed.append(_PaddingElement(row, EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)))
        }
        let column = _StackElement(children: boxed, axis: .vertical, spacing: 0, crossAlignment: 0, owner: host)
        let dark = _Appearance.isDarkNow
        let fill = NSColorBox(dark ? NSColor(white: 1, alpha: 0.05) : NSColor(white: 0, alpha: 0.03))
        parts.append(_LayeredElement(primary: column, secondary: _RoundedFillElement(fill, radius: 6), inFront: false, alignment: .center))
    }
    if !footer.isEmpty { parts.append(_PaddingElement(_single(footer), EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))) }
    return _StackElement(children: parts, axis: .vertical, spacing: 5, crossAlignment: 0, owner: host)
}
internal final class _SeparatorLineElement: _Element {
    override func sizeThatFits(_ p: _Proposal) -> CGSize { CGSize(width: p.width ?? 0, height: 1) }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        NSColorBox.separator.nsColor(dc).setFill()
        NSBezierPath(rect: _rect(10, 0, max(0, frame.size.width - 20), 1)).fill()
    }
}

// MARK: - Sections, labels, labeled content, disclosure groups

extension Section where Parent == EmptyView, Content: View, Footer: View {
    public init(footer: Footer, @ViewBuilder content: () -> Content) {
        self.init(header: EmptyView(), content: content(), footer: footer, isExpanded: nil)
    }
}
extension Label where Title == Text, Icon == Image {
    public init<S: StringProtocol>(_ title: S, image name: String) {
        self.init(title: { Text(title) }, icon: { Image(name) })
    }
}
extension LabeledContent where Label == Text, Content: View {
    public init<S: StringProtocol>(_ title: S, @ViewBuilder content: () -> Content) {
        self.init(content: content, label: { Text(title) })
    }
}
extension DisclosureGroup where Label == Text {
    public init(_ titleKey: LocalizedStringKey, isExpanded: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) {
        self.init(isExpanded: isExpanded, content: content, label: { Text(titleKey) })
    }
}

// MARK: - Menu

extension Menu {
    public init(@ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label, primaryAction: @escaping () -> Void) {
        self.init(content: content, label: label)
        self.primaryAction = primaryAction
    }
}
internal struct _MenuOrderKey: EnvironmentKey {
    static var defaultValue: MenuOrder { .automatic }
}
extension View {
    public func menuOrder(_ order: MenuOrder) -> some View {
        modifier(_EnvironmentChange { $0[_MenuOrderKey.self] = order })
    }
}

// MARK: - Slider

extension Slider {
    public init<V: BinaryFloatingPoint>(value: Binding<V>, in bounds: ClosedRange<V>, onEditingChanged: @escaping (Bool) -> Void = { _ in },
                                        minimumValueLabel: ValueLabel, maximumValueLabel: ValueLabel, @ViewBuilder label: () -> Label)
        where V.Stride: BinaryFloatingPoint {
        self.init(_value: value, bounds: bounds, step: nil, edit: onEditingChanged)
        let l = label()
        labels = _SliderLabels(label: _LabelSource { _resolveView(l, $0) },
                               minimum: _LabelSource { _resolveView(minimumValueLabel, $0) },
                               maximum: _LabelSource { _resolveView(maximumValueLabel, $0) })
    }
    internal init<V: BinaryFloatingPoint>(_value value: Binding<V>, bounds: ClosedRange<V>, step: V.Stride?, edit: @escaping (Bool) -> Void)
        where V.Stride: BinaryFloatingPoint {
        self.edit = edit
        update = { fraction in
            var next = bounds.lowerBound + V(fraction) * (bounds.upperBound - bounds.lowerBound)
            if let step = step, step > 0 {
                let steps = ((next - bounds.lowerBound) / V(step)).rounded()
                next = min(bounds.upperBound, max(bounds.lowerBound, bounds.lowerBound + steps * V(step)))
            }
            if value.wrappedValue != next { value.wrappedValue = next }
        }
        fraction = {
            let span = bounds.upperBound - bounds.lowerBound
            return span > 0 ? Double((value.wrappedValue - bounds.lowerBound) / span) : 0
        }
    }
}
extension Slider where ValueLabel == EmptyView {
    public init<V: BinaryFloatingPoint>(value: Binding<V>, in bounds: ClosedRange<V> = 0...1, onEditingChanged: @escaping (Bool) -> Void = { _ in },
                                        @ViewBuilder label: () -> Label) where V.Stride: BinaryFloatingPoint {
        self.init(_value: value, bounds: bounds, step: nil, edit: onEditingChanged)
        let l = label()
        labels = _SliderLabels(label: _LabelSource { _resolveView(l, $0) }, minimum: nil, maximum: nil)
    }
}
extension Slider where Label == EmptyView, ValueLabel == EmptyView {
    public init<V: BinaryFloatingPoint>(value: Binding<V>, in bounds: ClosedRange<V>, step: V.Stride = 1, onEditingChanged: @escaping (Bool) -> Void = { _ in })
        where V.Stride: BinaryFloatingPoint {
        self.init(_value: value, bounds: bounds, step: step, edit: onEditingChanged)
    }
}

// MARK: - Stepper

internal final class _StepperArrowElement: _Element {
    let up: Bool
    init(up: Bool) { self.up = up }
    override func sizeThatFits(_ p: _Proposal) -> CGSize { CGSize(width: 15, height: 10) }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        let w = frame.size.width, h = frame.size.height
        let dark = _Appearance.isDarkNow
        NSColorBox(dark ? NSColor(white: 1, alpha: 0.14) : NSColor.white).nsColor(dc).setFill()
        let corner: CGFloat = 4
        NSBezierPath(roundedRect: _rect(0.5, up ? 0.5 : 0, w - 1, h - 0.5), xRadius: corner, yRadius: corner).fill()
        NSColorBox(dark ? NSColor(white: 1, alpha: 0.25) : NSColor(white: 0, alpha: 0.22)).nsColor(dc).setStroke()
        let border = NSBezierPath(roundedRect: _rect(0.5, up ? 0.5 : 0, w - 1, h - 0.5), xRadius: corner, yRadius: corner)
        border.lineWidth = 0.5
        border.stroke()
        let arrow = NSBezierPath()
        let cx = w / 2, cy = h / 2
        if up {
            arrow.move(to: CGPoint(x: cx - 3, y: cy + 1.5)); arrow.line(to: CGPoint(x: cx, y: cy - 1.5)); arrow.line(to: CGPoint(x: cx + 3, y: cy + 1.5))
        } else {
            arrow.move(to: CGPoint(x: cx - 3, y: cy - 1.5)); arrow.line(to: CGPoint(x: cx, y: cy + 1.5)); arrow.line(to: CGPoint(x: cx + 3, y: cy - 1.5))
        }
        arrow.lineWidth = 1.3
        NSColorBox(NSColor.labelColor).nsColor(dc).setStroke()
        arrow.stroke()
    }
}

public struct Stepper<Label: View>: View {
    internal var label: Label
    internal var onIncrement: (() -> Void)?
    internal var onDecrement: (() -> Void)?
    internal var onEditingChanged: (Bool) -> Void
    public init(@ViewBuilder label: () -> Label, onIncrement: (() -> Void)?, onDecrement: (() -> Void)?,
                onEditingChanged: @escaping (Bool) -> Void = { _ in }) {
        self.label = label()
        self.onIncrement = onIncrement
        self.onDecrement = onDecrement
        self.onEditingChanged = onEditingChanged
    }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension Stepper where Label == Text {
    public init<S: StringProtocol>(_ title: S, onIncrement: (() -> Void)?, onDecrement: (() -> Void)?,
                                   onEditingChanged: @escaping (Bool) -> Void = { _ in }) {
        self.init(label: { Text(title) }, onIncrement: onIncrement, onDecrement: onDecrement, onEditingChanged: onEditingChanged)
    }
}
extension Stepper {
    public init<V: Strideable>(value: Binding<V>, in bounds: ClosedRange<V>, step: V.Stride = 1,
                               onEditingChanged: @escaping (Bool) -> Void = { _ in }, @ViewBuilder label: () -> Label) {
        self.init(label: label, onIncrement: {
            let next = value.wrappedValue.advanced(by: step)
            value.wrappedValue = min(bounds.upperBound, next)
        }, onDecrement: {
            let next = value.wrappedValue.advanced(by: -step)
            value.wrappedValue = max(bounds.lowerBound, next)
        }, onEditingChanged: onEditingChanged)
    }
}
extension Stepper: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        let enabled = ctx.env._isEnabled
        let edit = onEditingChanged
        func button(_ up: Bool, _ action: (() -> Void)?) -> _Element {
            let arrow = _StepperArrowElement(up: up)
            guard let action = action, enabled else { return _OpacityElement(arrow, 0.45) }
            return _ButtonElement(arrow, path: ctx.path.appending(up ? -1 : -2), enabled: true) {
                edit(true)
                action()
                edit(false)
            }
        }
        let arrows = _StackElement(children: [button(true, onIncrement), button(false, onDecrement)], axis: .vertical, spacing: 0, crossAlignment: 0.5)
        if ctx.env[_LabelsHiddenKey.self] { return [arrows] }
        let labels = _resolveView(label, ctx.child(0))
        if labels.isEmpty { return [arrows] }
        return [_StackElement(children: [_single(labels), arrows], axis: .horizontal, spacing: 6, crossAlignment: 0.5)]
    }
}

// MARK: - Navigation and help

/// On macOS a NavigationView shows its views side by side (sidebar, content, detail).
public struct NavigationView<Content: View>: View {
    internal var content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension NavigationView: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        var inner = ctx.child(0)
        inner.stackAxis = .horizontal
        let columns = _resolveView(content, inner)
        if columns.count <= 1 { return columns }
        var parts: [_Element] = []
        for (i, column) in columns.enumerated() {
            if i > 0 { parts.append(_VerticalHairlineElement()) }
            parts.append(column)
        }
        return [_StackElement(children: parts, axis: .horizontal, spacing: 0, crossAlignment: 0, owner: ctx.host)]
    }
}
internal final class _VerticalHairlineElement: _Element {
    override func sizeThatFits(_ p: _Proposal) -> CGSize { CGSize(width: 1, height: p.height ?? 0) }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        NSColorBox.separator.nsColor(dc).setFill()
        NSBezierPath(rect: _rect(0, 0, 1, frame.size.height)).fill()
    }
}

/// The round help button; a click opens the Help Book anchor through NSHelpManager when that is available.
public struct HelpLink: View {
    internal var action: () -> Void
    public init(action: @escaping () -> Void) { self.action = action }
    public init(anchor: String, book: String) {
        // No Help Book viewer exists in this runtime; the button reports the request instead of opening it.
        action = { _unsupported("HelpLink (no help viewer: anchor \(anchor) in \(book))") }
    }
    public var body: some View {
        Button(action: action) { Text("?") }.buttonStyle(_HelpButtonStyle())
    }
}
internal struct _HelpButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .frame(width: 21, height: 21)
            .foregroundColor(Color(NSColor.controlTextColor))
            .background(Circle().fill(Color(NSColor.controlColor).opacity(configuration.isPressed ? 0.6 : 1)))
            .overlay(Circle().stroke(Color(NSColor(white: 0, alpha: 0.2)), lineWidth: 0.5))
    }
}

// MARK: - Bindings to collections

extension Binding: Sequence where Value: MutableCollection {
    public typealias Element = Binding<Value.Element>
    public typealias Iterator = IndexingIterator<Binding<Value>>
    public typealias SubSequence = Slice<Binding<Value>>
}
extension Binding: Collection where Value: MutableCollection {
    public typealias Index = Value.Index
    public typealias Indices = Value.Indices
    public var startIndex: Binding<Value>.Index { wrappedValue.startIndex }
    public var endIndex: Binding<Value>.Index { wrappedValue.endIndex }
    public var indices: Value.Indices { wrappedValue.indices }
    public func index(after i: Binding<Value>.Index) -> Binding<Value>.Index { wrappedValue.index(after: i) }
    public func formIndex(after i: inout Binding<Value>.Index) { wrappedValue.formIndex(after: &i) }
    public subscript(position: Binding<Value>.Index) -> Binding<Value>.Element {
        let location = self.location
        var result = Binding<Value.Element>(get: { location.get()[position] }, set: { newValue, transaction in
            var value = location.get()
            value[position] = newValue
            location.set(value, transaction: transaction)
        })
        result.transaction = transaction
        return result
    }
}
extension Binding: BidirectionalCollection where Value: BidirectionalCollection, Value: MutableCollection {
    public func index(before i: Binding<Value>.Index) -> Binding<Value>.Index { wrappedValue.index(before: i) }
    public func formIndex(before i: inout Binding<Value>.Index) { wrappedValue.formIndex(before: &i) }
}
extension Binding: RandomAccessCollection where Value: MutableCollection, Value: RandomAccessCollection {}
extension Binding: Identifiable where Value: Identifiable {
    public var id: Value.ID { wrappedValue.id }
    public typealias ID = Value.ID
}

extension MutableCollection {
    /// Moves the elements at the offsets before the element at `destination` (SwiftUI's List reordering helper).
    public mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let count = self.count
        let moving = source.filter { $0 >= 0 && $0 < count }
        guard !moving.isEmpty else { return }
        var all = Array(self)
        let picked = moving.map { all[$0] }
        let before = moving.filter { $0 < destination }.count
        for offset in moving.reversed() { all.remove(at: offset) }
        let target = Swift.max(0, Swift.min(all.count, destination - before))
        all.insert(contentsOf: picked, at: target)
        var index = startIndex
        for element in all {
            self[index] = element
            formIndex(after: &index)
        }
    }
}

// MARK: - Scroll geometry, transactions, transitions


public struct AnimationCompletionCriteria: Hashable, Sendable {
    internal var raw: Int
    public static var logicallyComplete: AnimationCompletionCriteria { AnimationCompletionCriteria(raw: 0) }
    public static var removed: AnimationCompletionCriteria { AnimationCompletionCriteria(raw: 1) }
}
extension Transaction {
    /// State changes are not animated in this runtime: every animation is complete when the change is applied, so
    /// the completion runs on the next main-queue turn (after the change has been drawn).
    public mutating func addAnimationCompletion(criteria: AnimationCompletionCriteria = .logicallyComplete, _ completion: @escaping () -> Void) {
        DispatchQueue.main.async { completion() }
    }
}

/// Moves the view in from (and out to) an edge. Views are inserted at once here, so only the identity phase is drawn.
public struct MoveTransition: Transition {
    public var edge: Edge
    public init(edge: Edge) { self.edge = edge }
    public func body(content: Content, phase: TransitionPhase) -> some View {
        content.modifier(_MoveTransitionOffset(edge: edge, active: !phase.isIdentity))
    }
}
internal struct _MoveTransitionOffset: ViewModifier, _PrimitiveModifier {
    let edge: Edge
    let active: Bool
    typealias Body = Never
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        guard active else { return content(ctx) }
        return content(ctx).map { _EdgeOffsetElement($0, edge: edge) }
    }
}
internal final class _EdgeOffsetElement: _WrapperElement {
    let edge: Edge
    init(_ child: _Element, edge: Edge) { self.edge = edge; super.init(child) }
    override func place(in rect: CGRect) {
        frame = rect
        let w = rect.size.width, h = rect.size.height
        let dx: CGFloat = edge == .leading ? -w : edge == .trailing ? w : 0
        let dy: CGFloat = edge == .top ? -h : edge == .bottom ? h : 0
        child.place(in: _rect(dx, dy, w, h))
    }
}

// MARK: - Keyframes

public protocol KeyframeTrackContent<Value> {
    associatedtype Value: Animatable
}
internal protocol _KeyframeSegments {
    func _segments() -> [(value: Any, duration: Double, curve: UnitCurve)]
}

public struct LinearKeyframe<Value: Animatable>: KeyframeTrackContent {
    internal var to: Value
    internal var duration: Double
    internal var timingCurve: UnitCurve
    public init(_ to: Value, duration: Double, timingCurve: UnitCurve = .linear) {
        self.to = to
        self.duration = duration
        self.timingCurve = timingCurve
    }
}
extension LinearKeyframe: _KeyframeSegments {
    func _segments() -> [(value: Any, duration: Double, curve: UnitCurve)] { [(to, duration, timingCurve)] }
}

public struct _KeyframeTrackContentPair<First: KeyframeTrackContent, Second: KeyframeTrackContent>: KeyframeTrackContent where First.Value == Second.Value {
    public typealias Value = First.Value
    internal var first: First
    internal var second: Second
}
extension _KeyframeTrackContentPair: _KeyframeSegments {
    func _segments() -> [(value: Any, duration: Double, curve: UnitCurve)] {
        ((first as? _KeyframeSegments)?._segments() ?? []) + ((second as? _KeyframeSegments)?._segments() ?? [])
    }
}

@resultBuilder
public struct KeyframeTrackContentBuilder<Value: Animatable> {
    public static func buildExpression<K: KeyframeTrackContent>(_ expression: K) -> K where Value == K.Value { expression }
    public static func buildPartialBlock<K: KeyframeTrackContent>(first: K) -> K where Value == K.Value { first }
    public static func buildPartialBlock<A: KeyframeTrackContent, N: KeyframeTrackContent>(accumulated: A, next: N) -> some KeyframeTrackContent<Value>
        where Value == A.Value, A.Value == N.Value {
        _KeyframeTrackContentPair(first: accumulated, second: next)
    }
}

/// The keyframes of one property of an animated value. `value(at:)` interpolates them (used where keyframes are
/// evaluated; the keyframe animator itself shows the initial value, see Modifiers3.swift).
public struct KeyframeTrack<Root, TrackValue: Animatable, Content: KeyframeTrackContent>: Keyframes where TrackValue == Content.Value {
    public typealias Value = Root
    internal var keyPath: WritableKeyPath<Root, TrackValue>
    internal var content: Content
    public init(_ keyPath: WritableKeyPath<Root, TrackValue>, @KeyframeTrackContentBuilder<TrackValue> content: () -> Content) {
        self.keyPath = keyPath
        self.content = content()
    }
    internal func value(at time: Double, from initial: Root) -> Root {
        var result = initial
        var start = initial[keyPath: keyPath]
        var elapsed = 0.0
        for segment in (content as? _KeyframeSegments)?._segments() ?? [] {
            guard let target = segment.value as? TrackValue else { continue }
            if time <= elapsed + segment.duration, segment.duration > 0 {
                let t = segment.curve.value(at: max(0, (time - elapsed) / segment.duration))
                var delta = target.animatableData - start.animatableData
                delta.scale(by: t)
                var current = start
                current.animatableData = start.animatableData + delta
                result[keyPath: keyPath] = current
                return result
            }
            elapsed += segment.duration
            start = target
        }
        result[keyPath: keyPath] = start
        return result
    }
}

public struct _KeyframesPair<First: Keyframes, Second: Keyframes>: Keyframes where First.Value == Second.Value {
    public typealias Value = First.Value
    internal var first: First
    internal var second: Second
}

@resultBuilder
public struct KeyframesBuilder<Value> {
    public static func buildExpression<K: Keyframes>(_ expression: K) -> K where Value == K.Value { expression }
    public static func buildFinalResult<K: Keyframes>(_ component: K) -> K where Value == K.Value { component }
    public static func buildPartialBlock<K: Keyframes>(first: K) -> K where Value == K.Value { first }
    public static func buildPartialBlock<A: Keyframes, N: Keyframes>(accumulated: A, next: N) -> some Keyframes<Value>
        where Value == A.Value, A.Value == N.Value {
        _KeyframesPair(first: accumulated, second: next)
    }
}

// MARK: - Shader libraries

extension Shader {
    /// An argument of a shader function call.
    public struct Argument: Equatable, Sendable {
        internal enum Value: Equatable, Sendable { case float(Float), color(Color), boundingRect }
        internal var value: Value
        public static func float<T: BinaryFloatingPoint>(_ x: T) -> Shader.Argument { Argument(value: .float(Float(x))) }
        public static func color(_ color: Color) -> Shader.Argument { Argument(value: .color(color)) }
        public static var boundingRect: Shader.Argument { Argument(value: .boundingRect) }
        /// Four numbers, as the shader reads them.
        internal func numbers(_ size: CGSize, _ environment: EnvironmentValues) -> [Float] {
            switch value {
            case .float(let x): return [x, 0, 0, 0]
            case .boundingRect: return [0, 0, Float(size.width), Float(size.height)]
            case .color(let c):
                let s = c.resolve(in: environment)   // (premultiplied, as the colours of the picture)
                return [s.red * s.opacity, s.green * s.opacity, s.blue * s.opacity, s.opacity]
            }
        }
    }
}

@dynamicCallable
public struct ShaderFunction: Equatable, Sendable {
    public var library: ShaderLibrary
    public var name: String
    public init(library: ShaderLibrary, name: String) {
        self.library = library
        self.name = name
    }
    public func dynamicallyCall(withArguments args: [Shader.Argument]) -> Shader {
        Shader(name: name, library: library.bundlePath, arguments: args)
    }
}

@dynamicMemberLookup
public struct ShaderLibrary: Equatable, Sendable {
    internal var bundlePath: String?
    public static let `default` = ShaderLibrary(bundlePath: nil)
    public static func bundle(_ bundle: Bundle) -> ShaderLibrary { ShaderLibrary(bundlePath: bundle.bundlePath) }
    public subscript(dynamicMember name: String) -> ShaderFunction { ShaderFunction(library: self, name: name) }
}
