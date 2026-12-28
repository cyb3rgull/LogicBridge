// LogicBridge SwiftUI — Gestures.swift
// Tap gestures, hover, keyboard presses and focus.
import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import AppKit

@frozen
public struct EventModifiers: OptionSet {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let capsLock = EventModifiers(rawValue: 1 << 0)
    public static let shift = EventModifiers(rawValue: 1 << 1)
    public static let control = EventModifiers(rawValue: 1 << 2)
    public static let option = EventModifiers(rawValue: 1 << 3)
    public static let command = EventModifiers(rawValue: 1 << 4)
    public static let numericPad = EventModifiers(rawValue: 1 << 5)
    public static let function = EventModifiers(rawValue: 1 << 6)
    public static let all: EventModifiers = [.capsLock, .shift, .control, .option, .command, .numericPad, .function]

    internal init(_ flags: NSEventModifierFlags) {
        var value: EventModifiers = []
        if flags.contains(.capsLock) { value.insert(.capsLock) }
        if flags.contains(.shift) { value.insert(.shift) }
        if flags.contains(.control) { value.insert(.control) }
        if flags.contains(.option) { value.insert(.option) }
        if flags.contains(.command) { value.insert(.command) }
        if flags.contains(.numericPad) { value.insert(.numericPad) }
        if flags.contains(.function) { value.insert(.function) }
        self = value
    }
}

@frozen
public struct GestureMask: OptionSet {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let none = GestureMask([])
    public static let gesture = GestureMask(rawValue: 1 << 0)
    public static let subviews = GestureMask(rawValue: 1 << 1)
    public static let all: GestureMask = [.gesture, .subviews]
}

public struct _GestureInputs { @usableFromInline init() {} }
public struct _GestureOutputs<Value> { @usableFromInline init() {} }

public protocol Gesture<Value> {
    associatedtype Value
    static func _makeGesture(gesture: _GraphValue<Self>, inputs: _GestureInputs) -> _GestureOutputs<Value>
    associatedtype Body: Gesture
    var body: Body { get }
}
extension Gesture {
    public static func _makeGesture(gesture: _GraphValue<Self>, inputs: _GestureInputs) -> _GestureOutputs<Value> { _GestureOutputs() }
}
extension Never: Gesture {
    public typealias Value = Never
}
extension Gesture where Body == Never {
    public var body: Never { fatalError("SwiftUI (LogicBridge): body of a primitive gesture was requested") }
}

/// What this implementation recognises of a gesture value: clicks.
internal struct _TapRecognizer {
    var count = 1
    var modifiers: EventModifiers?
    var ended: (() -> Void)?
}
internal protocol _TapSource {
    func _tap() -> _TapRecognizer?
}

public struct TapGesture: Gesture {
    public var count: Int
    public init(count: Int = 1) { self.count = count }
    public typealias Value = ()
    public typealias Body = Never
}
extension TapGesture: _TapSource {
    func _tap() -> _TapRecognizer? { _TapRecognizer(count: count) }
}

@frozen
public struct _EndedGesture<Content: Gesture>: Gesture {
    public var content: Content
    public var callback: (Content.Value) -> Void
    public typealias Value = Content.Value
    public typealias Body = Never
}
extension _EndedGesture: _TapSource {
    func _tap() -> _TapRecognizer? {
        guard var tap = (content as? _TapSource)?._tap() else { return nil }
        let previous = tap.ended
        // A tap's value is (): the cast only fails for gestures this implementation does not recognise.
        if let callback = callback as? (()) -> Void {
            tap.ended = { previous?(); callback(()) }
        }
        return tap
    }
}

@frozen
public struct _ModifiersGesture<Content: Gesture>: Gesture {
    public var content: Content
    public var modifiers: EventModifiers
    public typealias Value = Content.Value
    public typealias Body = Never
}
extension _ModifiersGesture: _TapSource {
    func _tap() -> _TapRecognizer? {
        guard var tap = (content as? _TapSource)?._tap() else { return nil }
        tap.modifiers = modifiers
        return tap
    }
}

extension Gesture {
    public func onEnded(_ action: @escaping (Value) -> Void) -> _EndedGesture<Self> { _EndedGesture(content: self, callback: action) }
    public func modifiers(_ modifiers: EventModifiers) -> _ModifiersGesture<Self> { _ModifiersGesture(content: self, modifiers: modifiers) }
}

/// Reacts to clicks on its content. `exclusive` gestures (the default and high priority ones) take the click.
internal final class _TapElement: _InteractiveElement {
    let child: _Element
    let tap: _TapRecognizer
    init(_ child: _Element, path: _Path, tap: _TapRecognizer) {
        self.child = child; self.tap = tap
        super.init()
        layoutPriority = child.layoutPriority
        if !child.traits.isEmpty { traits = child.traits; traits[_accessibilityTraitID] = nil }   // as every modifier (see _WrapperElement)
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
    override func accepts(clickCount: Int, modifiers: EventModifiers) -> Bool {
        if clickCount < tap.count { return false }
        if let wanted = tap.modifiers, !modifiers.contains(wanted) { return false }
        return true
    }
    override func mouseUp(_ host: _Host, inside: Bool) { if inside { tap.ended?() } }
}

internal struct _GestureModifier<G: Gesture>: ViewModifier, _PrimitiveModifier {
    let gesture: G
    let name: String
    var mask: GestureMask = .all
    typealias Body = Never
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        guard mask.contains(.gesture), ctx.env.isEnabled else { return content(ctx) }
        // Reserve a subtree outside content (0) and dynamic fields (-1, -2, ...).
        guard let choices = _pointerChoices(gesture, ctx.child(Int.min)), !choices.isEmpty else {
            _unsupported("\(name) with \(G.self) (unrecognised gesture)")
            return content(ctx)
        }
        // Keep ordinary taps on the original hit-test path. Stateful taps
        // need the press session's end/cancellation handling.
        if choices.count == 1, let choice = choices.first, choice.reset == nil,
           case .tap(let count) = choice.kind {
            let tap = _TapRecognizer(count: count, modifiers: choice.required) {
                choice.changed?(())
                choice.ended?(())
            }
            return _each(content(ctx), ctx.path) { _TapElement($0, path: $1, tap: tap) }
        }
        return _together(content(ctx)) { _DragElement($0, choices, name, ctx.env[_SpacesKey.self]) }
    }
}

extension View {
    public func gesture<T: Gesture>(_ gesture: T, including mask: GestureMask = .all) -> some View {
        modifier(_GestureModifier(gesture: gesture, name: "gesture", mask: mask))
    }
    public func highPriorityGesture<T: Gesture>(_ gesture: T, including mask: GestureMask = .all) -> some View {
        modifier(_GestureModifier(gesture: gesture, name: "highPriorityGesture", mask: mask))
    }
    public func simultaneousGesture<T: Gesture>(_ gesture: T, including mask: GestureMask = .all) -> some View {
        modifier(_GestureModifier(gesture: gesture, name: "simultaneousGesture", mask: mask))
    }
    public func onTapGesture(count: Int = 1, perform action: @escaping () -> Void) -> some View {
        modifier(_GestureModifier(gesture: TapGesture(count: count).onEnded { action() }, name: "onTapGesture"))
    }
}

// MARK: - Hover

internal final class _HoverElement: _WrapperElement {
    let path: _Path
    let callback: (Bool) -> Void
    init(_ child: _Element, path: _Path, callback: @escaping (Bool) -> Void) {
        self.path = path; self.callback = callback
        super.init(child)
    }
}

@frozen
public struct _HoverRegionModifier: ViewModifier {
    public let callback: (Bool) -> Void
    @inlinable public init(_ callback: @escaping (Bool) -> Void) { self.callback = callback }
    public typealias Body = Never
}
extension _HoverRegionModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        _each(content(ctx), ctx.path) { _HoverElement($0, path: $1, callback: callback) }
    }
}

extension View {
    @inlinable public func onHover(perform action: @escaping (Bool) -> Void) -> some View {
        modifier(_HoverRegionModifier(action))
    }
}

// MARK: - Keyboard

public struct KeyEquivalent: Sendable {
    public var character: Character
    public init(_ character: Character) { self.character = character }
    public static let upArrow = KeyEquivalent("\u{F700}")
    public static let downArrow = KeyEquivalent("\u{F701}")
    public static let leftArrow = KeyEquivalent("\u{F702}")
    public static let rightArrow = KeyEquivalent("\u{F703}")
    public static let escape = KeyEquivalent("\u{1B}")
    public static let delete = KeyEquivalent("\u{8}")
    public static let deleteForward = KeyEquivalent("\u{F728}")
    public static let home = KeyEquivalent("\u{F729}")
    public static let end = KeyEquivalent("\u{F72B}")
    public static let pageUp = KeyEquivalent("\u{F72C}")
    public static let pageDown = KeyEquivalent("\u{F72D}")
    public static let clear = KeyEquivalent("\u{F739}")
    public static let tab = KeyEquivalent("\u{9}")
    public static let space = KeyEquivalent(" ")
    public static let `return` = KeyEquivalent("\r")
}
extension KeyEquivalent: Hashable {
    public static func == (lhs: KeyEquivalent, rhs: KeyEquivalent) -> Bool { lhs.character == rhs.character }
    public func hash(into hasher: inout Hasher) { hasher.combine(character) }
}
extension KeyEquivalent: ExpressibleByExtendedGraphemeClusterLiteral {
    public init(extendedGraphemeClusterLiteral: Character) { character = extendedGraphemeClusterLiteral }
    public typealias ExtendedGraphemeClusterLiteralType = Character
    public typealias UnicodeScalarLiteralType = Character
}

public struct KeyPress {
    public struct Phases: OptionSet {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let down = Phases(rawValue: 1 << 0)
        public static let `repeat` = Phases(rawValue: 1 << 1)
        public static let up = Phases(rawValue: 1 << 2)
        public static let all: Phases = [.down, .repeat, .up]
    }
    public enum Result {
        case handled
        case ignored
    }
    public let phase: Phases
    public let key: KeyEquivalent
    public let characters: String
    public let modifiers: EventModifiers
}

internal final class _KeyElement: _WrapperElement {
    let phases: KeyPress.Phases
    let key: KeyEquivalent?
    let action: (KeyPress) -> KeyPress.Result
    init(_ child: _Element, phases: KeyPress.Phases, key: KeyEquivalent?, action: @escaping (KeyPress) -> KeyPress.Result) {
        self.phases = phases; self.key = key; self.action = action
        super.init(child)
    }
}

internal struct _KeyPressModifier: ViewModifier, _PrimitiveModifier {
    let phases: KeyPress.Phases
    let key: KeyEquivalent?
    let action: (KeyPress) -> KeyPress.Result
    typealias Body = Never
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        _each(content(ctx), ctx.path) { child, _ in _KeyElement(child, phases: phases, key: key, action: action) }
    }
}

extension View {
    public func onKeyPress(_ key: KeyEquivalent, action: @escaping () -> KeyPress.Result) -> some View {
        modifier(_KeyPressModifier(phases: [.down, .repeat], key: key) { _ in action() })
    }
    public func onKeyPress(phases: KeyPress.Phases = [.down, .repeat], action: @escaping (KeyPress) -> KeyPress.Result) -> some View {
        modifier(_KeyPressModifier(phases: phases, key: nil, action: action))
    }
}

// MARK: - Focus

/// Where a `@FocusState` value lives; views bound to it with `focused(_:equals:)` follow and drive it.
internal final class _FocusLocation<Value: Hashable>: AnyLocation<Value> {
    var value: Value
    let reset: Value
    @_HostLink var host: _Host?
    init(_ value: Value, host: _Host) { self.value = value; reset = value; self.host = host }
    override func get() -> Value { value }
    override func set(_ newValue: Value) {
        if value == newValue { return }
        value = newValue
        $host?.changed(nil)
    }
}

@frozen
@propertyWrapper
public struct FocusState<Value: Hashable>: DynamicProperty {
    @frozen
    @propertyWrapper
    public struct Binding {
        @usableFromInline internal var binding: SwiftUI.Binding<Value>
        internal init(binding: SwiftUI.Binding<Value>) { self.binding = binding }
        public var wrappedValue: Value {
            get { binding.wrappedValue }
            nonmutating set { binding.wrappedValue = newValue }
        }
        public var projectedValue: FocusState<Value>.Binding { self }
    }

    @usableFromInline internal var value: Value
    @usableFromInline internal var location: AnyLocation<Value>?
    @usableFromInline internal var resetValue: Value

    public var wrappedValue: Value {
        get { location?.get() ?? value }
        nonmutating set { location?.set(newValue) }
    }
    public var projectedValue: FocusState<Value>.Binding {
        if let location = location { return Binding(binding: SwiftUI.Binding(location: location)) }
        let value = self.value
        return Binding(binding: SwiftUI.Binding(get: { value }, set: { _ in }))
    }
    public init() where Value == Bool {
        value = false
        location = nil
        resetValue = false
    }
    public init<T: Hashable>() where Value == T? {
        value = nil
        location = nil
        resetValue = nil
    }
}
extension FocusState: _InstallableProperty {
    static func _install(at pointer: UnsafeMutableRawPointer, _ ctx: _Context) {
        let p = pointer.assumingMemoryBound(to: FocusState<Value>.self)
        let initial = p.pointee.value
        let host = ctx.host
        p.pointee.location = host.slot(ctx.path) { _FocusLocation(initial, host: host) }
    }
}

/// Marks its content as able to take keyboard focus; clicks on it give it the focus.
internal final class _FocusElement: _WrapperElement {
    let path: _Path
    let onFocus: ((Bool) -> Void)?
    let wantsFocus: Bool
    init(_ child: _Element, path: _Path, wantsFocus: Bool, onFocus: ((Bool) -> Void)?) {
        self.path = path; self.onFocus = onFocus; self.wantsFocus = wantsFocus
        super.init(child)
    }
}

internal struct _FocusableModifier: ViewModifier, _PrimitiveModifier {
    let isFocusable: Bool
    typealias Body = Never
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        isFocusable ? _together(content(ctx)) { _FocusElement($0, path: ctx.path, wantsFocus: false, onFocus: nil) } : content(ctx)
    }
}

internal struct _FocusedModifier<Value: Hashable>: ViewModifier, _PrimitiveModifier {
    let binding: FocusState<Value>.Binding
    let value: Value
    let reset: Value?
    typealias Body = Never
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let binding = self.binding, value = self.value
        let wants = binding.wrappedValue == value
        ctx.host.followsFocus = true
        return _together(content(ctx)) { _FocusElement($0, path: ctx.path, wantsFocus: wants) { focused in
            if focused { binding.wrappedValue = value }
        } }
    }
}

extension View {
    public func focusable(_ isFocusable: Bool = true) -> some View { modifier(_FocusableModifier(isFocusable: isFocusable)) }
    public func focused<Value: Hashable>(_ binding: FocusState<Value>.Binding, equals value: Value) -> some View {
        modifier(_FocusedModifier(binding: binding, value: value, reset: nil))
    }
}

internal struct _DragSpec {
    let gesture: DragGesture
    var required: EventModifiers = []
    var changed: ((DragGesture.Value) -> Void)?
    var ended: ((DragGesture.Value) -> Void)?
}
internal protocol _DragSource { func _drag() -> _DragSpec? }

extension DragGesture: _DragSource {
    func _drag() -> _DragSpec? { _DragSpec(gesture: self) }
}
extension _ChangedGesture: _DragSource {
    func _drag() -> _DragSpec? {
        guard var spec = (content as? _DragSource)?._drag(),
              let next = callback as? (DragGesture.Value) -> Void else { return nil }
        let prior = spec.changed
        spec.changed = { prior?($0); next($0) }
        return spec
    }
}
extension _EndedGesture: _DragSource {
    func _drag() -> _DragSpec? {
        guard var spec = (content as? _DragSource)?._drag(),
              let next = callback as? (DragGesture.Value) -> Void else { return nil }
        let prior = spec.ended
        spec.ended = { prior?($0); next($0) }
        return spec
    }
}
extension _ModifiersGesture: _DragSource {
    func _drag() -> _DragSpec? {
        guard var spec = (content as? _DragSource)?._drag() else { return nil }
        spec.required.formUnion(modifiers)
        return spec
    }
}
extension Optional: _DragSource where Wrapped: _DragSource {
    func _drag() -> _DragSpec? { self?._drag() }
}

// MARK: - Type erasure and exclusive pointer gestures

// Preserve the original recognizer and callbacks across type erasure. The
// underlying gesture may itself be an exclusive gesture.
@usableFromInline
internal final class _ErasedGesture {
    let source: Any
    init(_ source: Any) { self.source = source }
}
@frozen
public struct AnyGesture<Value>: Gesture {
    public typealias Body = Never
    @usableFromInline internal let storage: _ErasedGesture
    public init<T: Gesture>(_ gesture: T) where T.Value == Value {
        storage = _ErasedGesture(gesture)
    }
}
extension AnyGesture: _DragSource, _TapSource, _ChoiceSource {
    func _drag() -> _DragSpec? { (storage.source as? _DragSource)?._drag() }
    func _tap() -> _TapRecognizer? { (storage.source as? _TapSource)?._tap() }
    func _choices(_ ctx: _Context, depth: Int) -> [_GestureChoice]? { _pointerChoices(storage.source, ctx, depth: depth) }
}

@frozen
public struct ExclusiveGesture<First: Gesture, Second: Gesture>: Gesture {
    @frozen
    public enum Value {
        case first(First.Value)
        case second(Second.Value)
    }
    public typealias Body = Never
    public var first: First
    public var second: Second
    public init(_ first: First, _ second: Second) {
        self.first = first
        self.second = second
    }
}
extension ExclusiveGesture.Value: Equatable where First.Value: Equatable, Second.Value: Equatable {}
extension Gesture {
    public func exclusively<Other: Gesture>(before other: Other) -> ExclusiveGesture<Self, Other> {
        ExclusiveGesture(self, other)
    }
}

public struct LongPressGesture: Gesture {
    public typealias Value = Bool
    public typealias Body = Never
    public var minimumDuration: Double
    public var maximumDistance: CGFloat
    public init(minimumDuration: Double = 0.5, maximumDistance: CGFloat = 10) {
        self.minimumDuration = minimumDuration
        self.maximumDistance = maximumDistance
    }
}

// A choice is immutable during recognition. Project leaf values through
// nested exclusive gestures only after selecting the winning recognizer.
internal struct _GestureChoice {
    enum Kind { case tap(Int), drag(DragGesture), hold(LongPressGesture), spatialTap(Int, CoordinateSpace), spatialEvents(CoordinateSpace) }
    let kind: Kind
    var required: EventModifiers = []
    var project: (Any) -> Any = { $0 }
    var changed: ((Any) -> Void)?
    var ended: ((Any) -> Void)?
    var reset: (() -> Void)?

    func accepts(_ flags: EventModifiers, _ clicks: Int) -> Bool {
        guard flags.contains(required) else { return false }
        if case .tap(let count) = kind { return clicks >= count }
        if case .spatialTap(let count, _) = kind { return clicks >= count }
        return true
    }
    func wrapped<T>(_ wrap: @escaping (T) -> Any) -> Self {
        var result = self
        let prior = project
        result.project = { value in
            let output = prior(value)
            guard let typed = output as? T else { return output }
            return wrap(typed)
        }
        return result
    }
    func observing<T>(_ action: @escaping (T) -> Void, end: Bool) -> Self {
        var result = self
        let prior = end ? ended : changed
        let convert = project
        let invoke: (Any) -> Void = { value in
            prior?(value)
            if let typed = convert(value) as? T { action(typed) }
        }
        if end { result.ended = invoke } else { result.changed = invoke }
        return result
    }
    static func drag(_ spec: _DragSpec) -> Self {
        var choice = Self(kind: .drag(spec.gesture), required: spec.required)
        if let action = spec.changed { choice = choice.observing(action, end: false) }
        if let action = spec.ended { choice = choice.observing(action, end: true) }
        return choice
    }
}

internal protocol _ChoiceSource { func _choices(_ ctx: _Context, depth: Int) -> [_GestureChoice]? }

// Resolve wrappers from outside in. A composite that declines recognition
// is terminal: never ask its primitive body for a fallback. Pass the depth
// through type erasure as well, so an indirect cycle cannot start over.
internal func _pointerChoices(_ source: Any, _ parent: _Context, depth: Int = 0) -> [_GestureChoice]? {
    guard depth < 48 else { return nil }
    // Identity survives rebuilding an AnyGesture box but changes when its
    // concrete gesture type changes, even for an identical Value type.
    let ctx = parent.child(Int(bitPattern: ObjectIdentifier(type(of: source))))
    if let wrapper = source as? _ChoiceSource {
        return wrapper._choices(ctx, depth: depth + 1)
    }
    if let drag = (source as? _DragSource)?._drag() { return [.drag(drag)] }
    if let tap = (source as? _TapSource)?._tap() {
        var result = _GestureChoice(kind: .tap(tap.count), required: tap.modifiers ?? [])
        if let callback = tap.ended { result.ended = { _ in callback() } }
        return [result]
    }
    return (source as? any Gesture)?._bodyChoices(ctx, depth: depth + 1)
}
extension Gesture {
    fileprivate func _bodyChoices(_ ctx: _Context, depth: Int) -> [_GestureChoice]? {
        // A custom gesture can declare a different Value and implement a
        // private recognizer. Never feed untyped events to such a gesture.
        guard Body.self != Never.self, Body.self != Self.self,
              Body.Value.self == Value.self else { return nil }
        // Install only the custom gesture, before body captures its fields.
        // Primitive wrappers carry projected state owned by their caller.
        var installed = self
        _installDynamicProperties(&installed, ctx)
        return _pointerChoices(installed.body, ctx, depth: depth)
    }
}
extension ExclusiveGesture: _ChoiceSource {
    func _choices(_ ctx: _Context, depth: Int) -> [_GestureChoice]? {
        guard let a = _pointerChoices(first, ctx.child(0), depth: depth),
              let b = _pointerChoices(second, ctx.child(1), depth: depth) else { return nil }
        return a.map { $0.wrapped(Value.first) } + b.map { $0.wrapped(Value.second) }
    }
}
extension LongPressGesture: _ChoiceSource {
    func _choices(_ ctx: _Context, depth: Int) -> [_GestureChoice]? { [_GestureChoice(kind: .hold(self))] }
}
extension _EndedGesture: _ChoiceSource {
    func _choices(_ ctx: _Context, depth: Int) -> [_GestureChoice]? {
        _pointerChoices(content, ctx, depth: depth)?.map { $0.observing(callback, end: true) }
    }
}
extension _ChangedGesture: _ChoiceSource {
    func _choices(_ ctx: _Context, depth: Int) -> [_GestureChoice]? {
        _pointerChoices(content, ctx, depth: depth)?.map { $0.observing(callback, end: false) }
    }
}
extension _ModifiersGesture: _ChoiceSource {
    func _choices(_ ctx: _Context, depth: Int) -> [_GestureChoice]? {
        _pointerChoices(content, ctx, depth: depth)?.map { var choice = $0; choice.required.formUnion(modifiers); return choice }
    }
}
extension Optional: _ChoiceSource where Wrapped: Gesture {
    func _choices(_ ctx: _Context, depth: Int) -> [_GestureChoice]? { flatMap { _pointerChoices($0, ctx, depth: depth) } }
}

internal final class _DragElement: _WrapperElement {
    let choices: [_GestureChoice]
    let kind: String
    let spaces: _Spaces
    var origin = _zeroPoint
    init(_ child: _Element, _ choices: [_GestureChoice], _ kind: String, _ spaces: _Spaces) {
        self.choices = choices; self.kind = kind; self.spaces = spaces
        super.init(child)
    }
    override func positionPlatformViews(_ origin: CGPoint, _ host: _Host) {
        self.origin = origin
        super.positionPlatformViews(origin, host)
    }
}

// The SDK shim omits NSEvent.timestamp. The installed NSEvent implements
// the standard Objective-C getter in NSEvent.subproj/NSEvent.m.
extension NSEvent {
    @NSManaged @objc(timestamp) internal var _lbEventTimestamp: Double
}

// Movement is measured from the event stream, even before a minimum drag
// distance is crossed. A busy run loop can deliver many events in one turn.
// Wall time anchors the public Date only, never the velocity calculation.
private struct _DragMotion {
    private var firstTime: Double?
    private var lastTime: Double = 0
    private var lastPoint = _zeroPoint
    private var lastMovement: Double?
    private var moving = CGSize(width: 0, height: 0)
    private(set) var velocity = CGSize(width: 0, height: 0)
    private(set) var elapsed: Double = 0

    mutating func record(_ point: CGPoint, timestamp: Double) {
        guard timestamp.isFinite, timestamp >= 0, point.x.isFinite, point.y.isFinite else { return }
        guard let first = firstTime else {
            firstTime = timestamp
            lastTime = timestamp
            lastPoint = point
            return
        }
        let dt = timestamp - lastTime
        // Coalesce duplicate or near-simultaneous samples rather than
        // dividing by an unreliable interval. Preserve a same-time mouse-up.
        guard dt >= 0.0001 else { return }
        let dx = point.x - lastPoint.x
        let dy = point.y - lastPoint.y
        lastPoint = point
        lastTime = timestamp
        elapsed = timestamp - first

        let idle = lastMovement.map { timestamp - $0 } ?? .infinity
        let stopWindow = 0.08
        if dx == 0 && dy == 0 {
            // A prompt button release can carry momentum. A held pointer
            // loses the estimate entirely before the next release.
            let weight = CGFloat(max(0, 1 - idle / stopWindow))
            velocity = CGSize(width: moving.width * weight, height: moving.height * weight)
            return
        }
        let seconds = CGFloat(dt)
        let weight = seconds / (seconds + 0.012)
        func axis(_ displacement: CGFloat, _ prior: CGFloat) -> CGFloat {
            let speed = displacement / seconds
            guard speed.isFinite else { return 0 }
            // Reset the filter on reversal so old motion cannot carry the
            // prediction past the cursor in the wrong direction.
            if idle >= stopWindow || prior * speed <= 0 { return speed }
            return prior + weight * (speed - prior)
        }
        moving = CGSize(width: axis(dx, moving.width), height: axis(dy, moving.height))
        velocity = moving
        lastMovement = timestamp
    }
}

// Capture the original coordinate basis and callbacks, never the transient element tree.
internal final class _DragSession {
    private struct Candidate {
        let choice: _GestureChoice
        let origin: CGPoint
    }
    private let start: CGPoint
    private let bounds: CGRect
    private let simultaneous: Bool
    @_HostLink private var host: _Host?
    private var candidates: [Candidate]
    private var drag: Candidate?
    private var last: CGPoint?
    private var current: CGPoint
    private var completed = false
    private var timer: Timer?
    private let began = Date()
    private var motion = _DragMotion()
    init(_ element: _DragElement, at point: CGPoint, flags: EventModifiers, clicks: Int, host: _Host) {
        self.host = host
        simultaneous = element.kind == "simultaneousGesture"
        start = point
        current = point
        bounds = CGRect(origin: element.origin, size: element.frame.size)
        candidates = element.choices.compactMap { choice in
            guard choice.accepts(flags, clicks) else { return nil }
            var origin = element.origin
            if case .drag(let d) = choice.kind {
                origin = _spaceOrigin(d.coordinateSpace, local: element.origin, spaces: element.spaces)
            }
            if case .spatialTap(_, let space) = choice.kind {
                origin = _spaceOrigin(space, local: element.origin, spaces: element.spaces)
            }
            if case .spatialEvents(let space) = choice.kind {
                origin = _spaceOrigin(space, local: element.origin, spaces: element.spaces)
            }
            return Candidate(choice: choice, origin: origin)
        }
    }
    deinit {
        timer?.invalidate()
        if !completed { drag?.choice.reset?() }
    }

    // One deadline for the highest-priority still-possible hold. A stale
    // timer cannot deliver into the next mouse sequence.
    private func wait(until date: Date) {
        guard timer == nil else { return }
        let next = Timer(fire: date, interval: 0, repeats: false) { [weak self] _ in
            guard let self = self, !self.completed else { return }
            self.timer = nil
            if self.update(self.current, ending: false), let host = self.host, let pressed = host.pressed {
                host.pressed = nil
                host.invalidate(pressed)
            }
        }
        timer = next
        RunLoop.main.add(next, forMode: .common)
    }

    func update(_ point: CGPoint, ending: Bool, timestamp: Double? = nil) -> Bool {
        if completed { return !simultaneous }
        if let timestamp = timestamp { motion.record(point, timestamp: timestamp) }
        current = point
        if drag == nil {
            let dx = point.x - start.x, dy = point.y - start.y
            let moved = dx * dx + dy * dy
            // A failed long press cannot revive after the pointer returns.
            let count = candidates.count
            candidates.removeAll {
                if case .hold(let h) = $0.choice.kind {
                    return moved > h.maximumDistance * h.maximumDistance
                }
                return false
            }
            if ending || candidates.count != count { timer?.invalidate(); timer = nil }
            for candidate in candidates {
                switch candidate.choice.kind {
                case .hold(let hold):
                    let deadline = began.addingTimeInterval(max(0, hold.minimumDuration))
                    if Date() >= deadline {
                        completed = true
                        candidate.choice.changed?(true)
                        candidate.choice.ended?(true)
                        candidate.choice.reset?()
                        return !simultaneous
                    }
                    if !ending { wait(until: deadline); return false }
                case .tap:
                    if ending && bounds._contains(point) {
                        completed = true
                        candidate.choice.changed?(())
                        candidate.choice.ended?(())
                        candidate.choice.reset?()
                        return !simultaneous
                    }
                case .drag(let gesture):
                    let distance = max(0, gesture.minimumDistance)
                    if moved >= distance * distance { drag = candidate }
                case .spatialTap:
                    if ending && bounds._contains(point) {
                        completed = true
                        let value = SpatialTapGesture.Value(location: CGPoint(x: point.x - candidate.origin.x, y: point.y - candidate.origin.y))
                        candidate.choice.changed?(value)
                        candidate.choice.ended?(value)
                        candidate.choice.reset?()
                        return !simultaneous
                    }
                case .spatialEvents:
                    drag = candidate
                }
                if drag != nil { break }
            }
        }
        guard let winner = drag else { return false }
        if case .spatialEvents = winner.choice.kind {
            let local = CGPoint(x: point.x - winner.origin.x, y: point.y - winner.origin.y)
            let event = SpatialEventCollection.Event(id: SpatialEventCollection.Event.ID(raw: 1), timestamp: timestamp ?? Date().timeIntervalSinceReferenceDate,
                                                     phase: ending ? .ended : .active, location: local, modifierKeys: [])
            let value = SpatialEventCollection([event])
            if ending { completed = true }
            if last != local || ending { last = local; winner.choice.changed?(value) }
            if ending {
                winner.choice.ended?(value)
                winner.choice.reset?()
            }
            return !simultaneous
        }
        let local = CGPoint(x: point.x - winner.origin.x, y: point.y - winner.origin.y)
        let initial = CGPoint(x: start.x - winner.origin.x, y: start.y - winner.origin.y)
        let value = DragGesture.Value(time: began.addingTimeInterval(motion.elapsed), location: local,
                                      startLocation: initial, sampledVelocity: motion.velocity)
        if ending { completed = true }
        if last != local { last = local; winner.choice.changed?(value) }
        if ending {
            winner.choice.ended?(value)
            winner.choice.reset?()
        }
        return !simultaneous
    }
}
