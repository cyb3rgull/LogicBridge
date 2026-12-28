// LogicBridge SwiftUI — Extras.swift
// Bindable, gradients, shadows, preferences, animations and the smaller modifiers.
import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import AppKit
import Combine
import Observation
import os

/// Changes environment values for the content (used by the style modifiers of this module).
internal struct _EnvironmentChange: ViewModifier, _PrimitiveModifier {
    let change: (inout EnvironmentValues) -> Void
    typealias Body = Never
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        var inner = ctx
        change(&inner.env)
        return content(inner)
    }
}

// MARK: - Bindable and observable objects in the environment

@dynamicMemberLookup
@propertyWrapper
public struct Bindable<Value> {
    public var wrappedValue: Value
    public var projectedValue: Bindable<Value> { self }
    @available(*, unavailable, message: "The wrapped value must be an object that conforms to Observable")
    public init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}
extension Bindable where Value: AnyObject {
    public subscript<Subject>(dynamicMember keyPath: ReferenceWritableKeyPath<Value, Subject>) -> Binding<Subject> {
        let root = wrappedValue
        return Binding<Subject>(get: { root[keyPath: keyPath] }, set: { root[keyPath: keyPath] = $0 })
    }
}
extension Bindable where Value: AnyObject, Value: Observable {
    public init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
    public init(_ wrappedValue: Value) { self.wrappedValue = wrappedValue }
    public init(projectedValue: Bindable<Value>) { self.wrappedValue = projectedValue.wrappedValue }
}

internal struct _ObjectKey<T: AnyObject>: Hashable {}
extension EnvironmentValues {
    internal subscript<T: AnyObject>(_object key: _ObjectKey<T>) -> T? {
        get { _objects[ObjectIdentifier(T.self)] as? T }
        set { _objects[ObjectIdentifier(T.self)] = newValue }
    }
    internal subscript<T: AnyObject>(_required key: _ObjectKey<T>) -> T {
        guard let object = _objects[ObjectIdentifier(T.self)] as? T else {
            fatalError("No Observable object of type \(T.self) found. A View.environment(_:) for \(T.self) may be missing as an ancestor of this view.")
        }
        return object
    }
}
extension ObservableObject {
    @usableFromInline
    internal static var environmentStore: WritableKeyPath<EnvironmentValues, Self?> { \EnvironmentValues[_object: _ObjectKey<Self>()] }
}
extension Environment {
    public init(_ objectType: Value.Type) where Value: AnyObject, Value: Observable {
        content = .keyPath(\EnvironmentValues[_required: _ObjectKey<Value>()])
    }
    public init<T>(_ objectType: T.Type) where Value == T?, T: AnyObject, T: Observable {
        content = .keyPath(\EnvironmentValues[_object: _ObjectKey<T>()])
    }
}
extension View {
    public func environment<T: AnyObject & Observable>(_ object: T?) -> some View {
        modifier(_EnvironmentChange { $0[_object: _ObjectKey<T>()] = object })
    }
}

// MARK: - Gradients

@frozen
public struct Gradient: Equatable {
    @frozen
    public struct Stop: Equatable {
        public var color: Color
        public var location: CGFloat
        public init(color: Color, location: CGFloat) {
            self.color = color
            self.location = location
        }
    }
    public var stops: [Gradient.Stop]
    public init(stops: [Gradient.Stop]) { self.stops = stops }
    public init(colors: [Color]) {
        let last = CGFloat(max(colors.count - 1, 1))
        stops = colors.enumerated().map { Stop(color: $0.element, location: CGFloat($0.offset) / last) }
    }
}

/// A resolved linear gradient, drawn across a rectangle between two unit points.
internal final class _GradientPaint {
    let colors: [NSColor]
    let locations: [CGFloat]
    let start: UnitPoint, end: UnitPoint
    init(colors: [NSColor], locations: [CGFloat], start: UnitPoint, end: UnitPoint) {
        self.colors = colors; self.locations = locations; self.start = start; self.end = end
    }
    func draw(in rect: CGRect, _ dc: _DrawContext) {
        let shown = dc.opacity >= 1 ? colors : colors.map { $0.withAlphaComponent($0.alphaComponent * dc.opacity) }
        guard shown.count > 1, let gradient = locations.withUnsafeBufferPointer({ NSGradient(colors: shown, atLocations: $0.baseAddress, colorSpace: NSColorSpace.sRGB) }) else {
            shown.first?.setFill()
            NSBezierPath(rect: rect).fill()
            return
        }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: rect).addClip()
        let a = CGPoint(x: rect.origin.x + rect.size.width * start.x, y: rect.origin.y + rect.size.height * start.y)
        let b = CGPoint(x: rect.origin.x + rect.size.width * end.x, y: rect.origin.y + rect.size.height * end.y)
        // Options 3 = draw before the start and after the end, as SwiftUI extends the end colours.
        gradient.draw(from: a, to: b, options: 3)
        NSGraphicsContext.restoreGraphicsState()
    }
}

@frozen
public struct LinearGradient: ShapeStyle, View {
    internal var gradient: Gradient
    internal var startPoint: UnitPoint
    internal var endPoint: UnitPoint
    public init(gradient: Gradient, startPoint: UnitPoint, endPoint: UnitPoint) {
        self.gradient = gradient
        self.startPoint = startPoint
        self.endPoint = endPoint
    }
    public init(colors: [Color], startPoint: UnitPoint, endPoint: UnitPoint) {
        self.init(gradient: Gradient(colors: colors), startPoint: startPoint, endPoint: endPoint)
    }
    public init(stops: [Gradient.Stop], startPoint: UnitPoint, endPoint: UnitPoint) {
        self.init(gradient: Gradient(stops: stops), startPoint: startPoint, endPoint: endPoint)
    }
    internal func _paint(_ env: EnvironmentValues) -> NSColorBox {
        let colors = gradient.stops.map { $0.color.provider.resolve(env).color }
        var box = NSColorBox(colors.first ?? NSColor.clear)
        box.gradient = _GradientPaint(colors: colors, locations: gradient.stops.map { $0.location }, start: startPoint, end: endPoint)
        return box
    }
    public func _apply(to shape: inout _ShapeStyle_Shape) { shape.result = _paint(shape.environment) }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension LinearGradient: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { [_FillElement(_paint(ctx.env))] }
}

// MARK: - Shadow

internal final class _ShadowElement: _WrapperElement {
    let color: NSColor
    let radius: CGFloat
    let offset: CGSize
    init(_ child: _Element, color: NSColor, radius: CGFloat, offset: CGSize) {
        self.color = color; self.radius = radius; self.offset = offset
        super.init(child)
    }
    override func draw(_ dc: _DrawContext) {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = color
        shadow.shadowBlurRadius = radius
        // The hosting view is flipped; AppKit shadows are measured in the unflipped base space.
        shadow.shadowOffset = CGSize(width: offset.width, height: -offset.height)
        shadow.set()
        super.draw(dc)
        NSGraphicsContext.restoreGraphicsState()
    }
}

@frozen
public struct _ShadowEffect: ViewModifier, Equatable {
    public var color: Color
    public var radius: CGFloat
    public var offset: CGSize
    @inlinable public init(color: Color, radius: CGFloat, offset: CGSize) {
        self.color = color
        self.radius = radius
        self.offset = offset
    }
    public static func == (a: _ShadowEffect, b: _ShadowEffect) -> Bool {
        a.color == b.color && a.radius == b.radius && a.offset.width == b.offset.width && a.offset.height == b.offset.height
    }
    public typealias Body = Never
}
extension _ShadowEffect: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let resolved = color.provider.resolve(ctx.env).color
        return content(ctx).map { _ShadowElement($0, color: resolved, radius: radius, offset: offset) }
    }
}
extension View {
    @inlinable public func shadow(color: Color = Color(.sRGBLinear, white: 0, opacity: 0.33), radius: CGFloat, x: CGFloat = 0, y: CGFloat = 0) -> some View {
        modifier(_ShadowEffect(color: color, radius: radius, offset: CGSize(width: x, height: y)))
    }
}

// MARK: - Preferences

public protocol PreferenceKey {
    associatedtype Value
    static var defaultValue: Value { get }
    static func reduce(value: inout Value, nextValue: () -> Value)
    static var _includesRemovedValues: Bool { get }
    static var _isReadableByHost: Bool { get }
    static func _preferenceValuesEqual(_ lhs: Value, _ rhs: Value) -> Bool
}
extension PreferenceKey {
    public static var _includesRemovedValues: Bool { false }
    public static var _isReadableByHost: Bool { false }
    public static func _preferenceValuesEqual(_ lhs: Value, _ rhs: Value) -> Bool { false }
}
extension PreferenceKey where Value: Equatable {
    public static func _preferenceValuesEqual(_ lhs: Value, _ rhs: Value) -> Bool { lhs == rhs }
}
extension PreferenceKey where Value: ExpressibleByNilLiteral {
    public static var defaultValue: Value { nil }
}

@frozen
public struct _PreferenceWritingModifier<Key: PreferenceKey>: ViewModifier {
    public var value: Key.Value
    @inlinable public init(key: Key.Type = Key.self, value: Key.Value) { self.value = value }
    public typealias Body = Never
}
extension _PreferenceWritingModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let reader = ctx.env[_PreferenceReader<Key>.self]
        reader?.append(value)
        if Key.self == PreferredColorSchemeKey.self {
            // SwiftUI applies the preferred scheme to the presenting window; here to the hosting view (its subtree is
            // everything the scheme concerns), and the views below see it at once.
            if let wanted = value as? ColorScheme?, let scheme = wanted, let view = ctx.host.view {
                let name = scheme == .dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua
                if view.appearance?.name != name { view.appearance = NSAppearance(named: name) }
                var inner = ctx
                inner.env._colorScheme = scheme
                return content(inner)
            }
        } else if reader == nil {
            _unsupported("preference \(Key.self) (no ancestor reads preferences yet)")
        }
        return content(ctx)
    }
}
public struct PreferredColorSchemeKey: PreferenceKey {
    public typealias Value = ColorScheme?
    public static func reduce(value: inout ColorScheme?, nextValue: () -> ColorScheme?) { value = value ?? nextValue() }
}
extension View {
    @inlinable public func preference<K: PreferenceKey>(key: K.Type = K.self, value: K.Value) -> some View {
        modifier(_PreferenceWritingModifier<K>(value: value))
    }
    @inlinable public func preferredColorScheme(_ colorScheme: ColorScheme?) -> some View {
        preference(key: PreferredColorSchemeKey.self, value: colorScheme)
    }
}

// MARK: - Animation timing (presentation still applies state changes immediately)

/// Standard timing functions. The two interior y coordinates are 0 and 1.
/// Use the same x coordinates as QuartzCore's CAMediaTimingFunction.
public struct UnitCurve: Equatable {
    private let x1, x2: Double
    public static let linear = UnitCurve(x1: 0, x2: 1)
    public static let easeIn = UnitCurve(x1: 0.42, x2: 1)
    public static let easeOut = UnitCurve(x1: 0, x2: 0.58)
    public static let easeInOut = UnitCurve(x1: 0.42, x2: 0.58)

    public func value(at progress: Double) -> Double {
        guard progress > 0 else { return 0 }
        guard progress < 1 else { return 1 }
        if self == .linear { return progress }
        // Time is x, not the Bezier parameter. Keep Newton steps bracketed
        // near the horizontal/vertical tangents at the endpoints.
        var lower = 0.0, upper = 1.0, t = progress
        for _ in 0..<24 {
            let s = 1 - t
            let error = t * (3 * s * (s * x1 + t * x2) + t * t) - progress
            if abs(error) < 1e-13 { break }
            if error < 0 { lower = t } else { upper = t }
            let slope = 3 * (s*s*x1 + 2*s*t*(x2-x1) + t*t*(1-x2))
            let next = t - error / slope
            t = next > lower && next < upper ? next : (lower + upper) * 0.5
        }
        return t * t * (3 - 2 * t)
    }
}

@usableFromInline
internal class AnimationBoxBase {
    let duration: Double
    let curve: UnitCurve?
    let delay: Double
    init(duration: Double, curve: UnitCurve? = nil, delay: Double = 0) {
        self.duration = duration
        self.curve = curve
        self.delay = delay
    }
}

@frozen
public struct Animation: Equatable {
    internal var box: AnimationBoxBase
    internal init(box: AnimationBoxBase) { self.box = box }
    public static let `default` = Animation(box: AnimationBoxBase(duration: 0.35))
    public static func linear(duration: Double) -> Animation { Animation(box: AnimationBoxBase(duration: duration, curve: .linear)) }
    public static var linear: Animation { linear(duration: 0.35) }
    public static func easeIn(duration: Double) -> Animation { Animation(box: AnimationBoxBase(duration: duration, curve: .easeIn)) }
    public static var easeIn: Animation { easeIn(duration: 0.35) }
    public static func easeInOut(duration: Double) -> Animation { Animation(box: AnimationBoxBase(duration: duration, curve: .easeInOut)) }
    public func delay(_ delay: Double) -> Animation {
        Animation(box: AnimationBoxBase(duration: box.duration, curve: box.curve, delay: box.delay + delay))
    }
    public static func == (lhs: Animation, rhs: Animation) -> Bool {
        lhs.box === rhs.box || (lhs.box.duration == rhs.box.duration &&
            lhs.box.curve == rhs.box.curve && lhs.box.delay == rhs.box.delay)
    }
}

public func withAnimation<Result>(_ animation: Animation? = .default, _ body: () throws -> Result) rethrows -> Result {
    if animation != nil { _unsupported("animated state changes (the new state is shown at once)") }
    return try body()
}

// MARK: - Text and font additions

extension Font {
    public func italic() -> Font {
        _unsupported("italic fonts (drawn upright)")
        return self
    }
}
extension Text {
    public func foregroundStyle<S: ShapeStyle>(_ style: S) -> Text {
        if let color = style as? Color { return foregroundColor(color) }
        var shape = _ShapeStyle_Shape(environment: EnvironmentValues(), result: nil)
        style._apply(to: &shape)
        guard let resolved = shape.result else { return self }
        return foregroundColor(Color(box: _NSColorProviderBox(resolved.color)))
    }
    public static func + (lhs: Text, rhs: Text) -> Text {
        if !lhs.modifiers.isEmpty || !rhs.modifiers.isEmpty {
            _unsupported("joining texts with different attributes (the attributes of the parts are dropped)")
        }
        let env = EnvironmentValues()
        return Text(verbatim: lhs._string(env) + rhs._string(env))
    }
}
extension Color {
    public init(_ name: String, bundle: Bundle? = nil) {
        if let color = NSColor(named: name, bundle: bundle) {
            self.init(box: _NSColorProviderBox(color))
        } else {
            _unsupported("named colour \"\(name)\" was not found in the asset catalog of \(bundle?.bundlePath ?? "the main bundle") (drawn clear)")
            self.init(box: _NSColorProviderBox(NSColor.clear))
        }
    }
}

// MARK: - Smaller modifiers

internal final class _ChangeSlot<V: Equatable> {
    var value: V
    init(_ value: V) { self.value = value }
}
internal struct _ChangeModifier<V: Equatable>: ViewModifier, _PrimitiveModifier {
    let value: V
    let initial: Bool
    let action: (V, V) -> Void
    typealias Body = Never
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let path = ctx.path.appending(-4000)
        var created = false
        let slot: _ChangeSlot<V> = ctx.host.slot(path) { created = true; return _ChangeSlot(value) }
        let action = self.action, new = value
        if created {
            if initial { DispatchQueue.main.async { action(new, new) } }
        } else if slot.value != new {
            let old = slot.value
            slot.value = new
            DispatchQueue.main.async { action(old, new) }
        }
        return content(ctx)
    }
}

internal final class _HelpElement: _WrapperElement {
    let text: String
    init(_ child: _Element, text: String) { self.text = text; super.init(child) }
}
internal struct _HelpModifier: ViewModifier, _PrimitiveModifier {
    let text: Text
    typealias Body = Never
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        [_HelpElement(_single(content(ctx)), text: text._string(ctx.env))]
    }
}

/// A presented popover: an AppKit NSPopover whose content is a hosting controller of the SwiftUI content.
internal final class _PopoverSlot {
    var popover: NSPopover?
    var controller: NSHostingController<AnyView>?
    var anchor = _rect(0, 0, 0, 0)
    var pending = false
    var isPresented: Binding<Bool>?
    var closeObserver: NSObjectProtocol?
    /// The popover closed by itself (a click elsewhere, Escape): the presentation binding becomes false, as on macOS.
    func observeClose(of popover: NSPopover) {
        if let old = closeObserver { NotificationCenter.default.removeObserver(old) }
        closeObserver = NotificationCenter.default.addObserver(forName: Notification.Name("NSPopoverDidCloseNotification"),
                                                               object: popover, queue: nil) { [weak self] _ in
            guard let self = self, self.popover === popover else { return }
            self.popover = nil
            if let binding = self.isPresented, binding.wrappedValue { binding.wrappedValue = false }
        }
    }
    deinit {
        if let old = closeObserver { NotificationCenter.default.removeObserver(old) }
        popover?.close()
    }
}

/// Records where its content is in the hosting view, so the popover can be attached to it.
internal final class _PopoverAnchorElement: _WrapperElement {
    let slot: _PopoverSlot
    init(_ child: _Element, slot: _PopoverSlot) { self.slot = slot; super.init(child) }
    override func positionPlatformViews(_ origin: CGPoint, _ host: _Host) {
        slot.anchor = _rect(origin.x, origin.y, frame.size.width, frame.size.height)
        super.positionPlatformViews(origin, host)
    }
}

internal struct _PopoverModifier<Content: View>: ViewModifier, _PrimitiveModifier {
    let isPresented: Binding<Bool>
    let arrowEdge: Edge
    let content: () -> Content
    typealias Body = Never
    func _resolve(content inner: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let slot: _PopoverSlot = ctx.host.slot(ctx.path.appending(-5500)) { _PopoverSlot() }
        let element = _PopoverAnchorElement(_single(inner(ctx)), slot: slot)
        slot.isPresented = isPresented
        if isPresented.wrappedValue {
            let view = AnyView(content())
            let env = ctx.env
            if let controller = slot.controller {
                controller.rootView = view
                (controller.view as? NSHostingView<AnyView>)?._host.baseEnvironment = env
            } else {
                let controller = NSHostingController(rootView: view)
                (controller.view as? NSHostingView<AnyView>)?._host.baseEnvironment = env
                slot.controller = controller
            }
            if slot.popover == nil, !slot.pending {
                // Shown after this layout pass, when the anchor's place in the hosting view is known.
                slot.pending = true
                let edge = arrowEdge
                DispatchQueue.main.async { [weak host = ctx.host, weak slot] in
                    guard let slot = slot, let host = host, let view = host.view, view.window != nil,
                          let controller = slot.controller else { slot?.pending = false; return }
                    slot.pending = false
                    let popover = NSPopover()
                    popover.contentViewController = controller
                    let size = controller.sizeThatFits(in: _zeroSize)
                    popover.contentSize = NSSize(width: ceil(max(size.width, 1)), height: ceil(max(size.height, 1)))
                    popover.behavior = .transient
                    // The arrow points at the anchor: an arrow on the top edge puts the popover below it.
                    let rectEdge: NSRectEdge
                    switch edge {
                    case .top: rectEdge = NSRectEdge(rawValue: 3)!
                    case .bottom: rectEdge = NSRectEdge(rawValue: 1)!
                    case .leading: rectEdge = NSRectEdge(rawValue: 2)!
                    case .trailing: rectEdge = NSRectEdge(rawValue: 0)!
                    }
                    slot.popover = popover
                    slot.observeClose(of: popover)
                    popover.showRelative(to: slot.anchor, of: view, preferredEdge: rectEdge)
                }
            }
        } else if let popover = slot.popover {
            slot.popover = nil
            popover.close()
        }
        return [element]
    }
}

extension View {
    public func onChange<V: Equatable>(of value: V, initial: Bool = false, _ action: @escaping (_ oldValue: V, _ newValue: V) -> Void) -> some View {
        modifier(_ChangeModifier(value: value, initial: initial, action: action))
    }
    public func help(_ text: Text) -> some View { modifier(_HelpModifier(text: text)) }
    public func popoverCore<Content: View>(isPresented: Binding<Bool>, attachmentAnchor: PopoverAttachmentAnchor, arrowEdges: Edge.Set?,
                                           isDetachable: Bool, content: @escaping () -> Content) -> some View {
        modifier(_PopoverModifier(isPresented: isPresented, arrowEdge: .top, content: content))
    }
    public func popover<Content: View>(isPresented: Binding<Bool>, attachmentAnchor: PopoverAttachmentAnchor = .rect(.bounds),
                                       arrowEdge: Edge = .top, content: @escaping () -> Content) -> some View {
        modifier(_PopoverModifier(isPresented: isPresented, arrowEdge: arrowEdge, content: content))
    }
    @inlinable public func background<V: View>(alignment: Alignment = .center, @ViewBuilder content: () -> V) -> some View {
        background(content(), alignment: alignment)
    }
    @inlinable public func cornerRadius(_ radius: CGFloat, antialiased: Bool = true) -> some View {
        clipShape(RoundedRectangle(cornerRadius: radius), style: FillStyle(antialiased: antialiased))
    }
}

// MARK: - Runtime issue log (used by inlined SwiftUI code in clients)

@usableFromInline
internal enum Log {
    @usableFromInline internal static var runtimeIssuesLog: OSLog = OSLog(subsystem: "com.apple.runtime-issues", category: "SwiftUI")
}

// A preference reader belongs to a single resolved subtree. A GeometryReader
// may replace only its own descendants during placement. Keep an ordered branch
// for that range, so siblings before and after it keep their reduction order.
private protocol _PreferenceBranch: AnyObject {
    func fork(in env: inout EnvironmentValues) -> _PreferenceBranch
    func resetForPlacement()
}
private enum _ActivePreferences: EnvironmentKey {
    static var defaultValue: [ObjectIdentifier: _PreferenceBranch] { [:] }
}

internal final class _GeometryPreferences: EnvironmentKey {
    static var defaultValue: _GeometryPreferences? { nil }
    private var roots: [_PreferenceBranch] = []
    private var branches: [_PreferenceBranch] = []
    private var retire: [() -> Void] = []
    private var built = false

    init(in env: inout EnvironmentValues) {
        let active = env[_ActivePreferences.self]
        roots = Array(active.values)
        for parent in roots { branches.append(parent.fork(in: &env)) }
        env[_GeometryPreferences.self]?.onRebuild { [weak self] in self?.retireAll() }
        env[_GeometryPreferences.self] = self
    }
    func onRebuild(_ remove: @escaping () -> Void) { retire.append(remove) }
    private func retireAll() {
        let removed = retire
        retire.removeAll()
        for remove in removed { remove() }
    }
    func resolve(_ build: () -> [_Element]) -> [_Element] {
        if built { for branch in branches { branch.resetForPlacement() } }
        built = true
        // Discard provisional observations only if the replacement subtree
        // no longer installed the corresponding slot.
        let previous = retire
        retire.removeAll()
        let nodes = build()
        for remove in previous { remove() }
        return nodes
    }
}

internal final class _PreferenceReader<K: PreferenceKey>: EnvironmentKey, _PreferenceBranch {
    static var defaultValue: _PreferenceReader<K>? { nil }
    private enum Part {
        case value(K.Value)
        case child(_PreferenceReader<K>)
    }
    private var parts: [Part] = []
    private weak var parent: _PreferenceReader<K>?
    private var cached: (value: K.Value, written: Bool)?
    var onReplacement: (() -> Void)?

    func install(in env: inout EnvironmentValues) {
        if let outer = env[_PreferenceReader<K>.self] {
            parent = outer
            outer.parts.append(.child(self))
        }
        env[_PreferenceReader<K>.self] = self
        env[_ActivePreferences.self][ObjectIdentifier(K.self)] = self
    }
    fileprivate func fork(in env: inout EnvironmentValues) -> _PreferenceBranch {
        let reader = _PreferenceReader<K>()
        reader.install(in: &env)
        return reader
    }
    func resetForPlacement() {
        parts.removeAll(keepingCapacity: true)
        changed()
    }
    private func changed() {
        cached = nil
        onReplacement?()
        parent?.changed()
    }
    func append(_ next: K.Value) { parts.append(.value(next)) }
    private func reduced() -> (value: K.Value, written: Bool) {
        if let cached = cached { return cached }
        var result = K.defaultValue
        var written = false
        for part in parts {
            let next: K.Value
            switch part {
            case .value(let x): next = x
            case .child(let reader):
                let child = reader.reduced()
                guard child.written else { continue }
                next = child.value
            }
            if written { K.reduce(value: &result, nextValue: { next }) }
            else { result = next; written = true }
        }
        cached = (result, written)
        return (result, written)
    }
    var value: K.Value { reduced().value }
}

@frozen
public struct _OverlayPreferenceModifier<Key: PreferenceKey, Overlay: View>: ViewModifier {
    public var transform: (Key.Value) -> Overlay
    public var alignment: Alignment
    public typealias Body = Never
}
extension _OverlayPreferenceModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let reader = _PreferenceReader<Key>()
        var inner = ctx
        reader.install(in: &inner.env)
        let primary = content(inner)
        // The overlay transform has already consumed the provisional value.
        // A geometry branch replaced during placement needs a fresh overlay.
        reader.onReplacement = { [weak host = ctx.host] in host?.invalidate() }
        var front = ctx.child(1)
        front.stackAxis = nil
        let overlay = _single(_resolveView(transform(reader.value), front))
        return primary.map { _LayeredElement(primary: $0, secondary: overlay, inFront: true, alignment: alignment) }
    }
}
extension View {
    public func overlayPreferenceValue<K: PreferenceKey, V: View>(_ key: K.Type,
        alignment: Alignment = .center, @ViewBuilder _ transform: @escaping (K.Value) -> V) -> some View {
        modifier(_OverlayPreferenceModifier<K, V>(transform: transform, alignment: alignment))
    }
}
