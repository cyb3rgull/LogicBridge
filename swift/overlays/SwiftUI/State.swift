// LogicBridge SwiftUI — State.swift
// Data flow: DynamicProperty, State, Binding, ObservedObject, StateObject, EnvironmentObject, Environment,
// EnvironmentValues and Transaction.
import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import Combine

// MARK: - DynamicProperty

public protocol DynamicProperty {
    static func _makeProperty<V>(in buffer: inout _DynamicPropertyBuffer, container: _GraphValue<V>, fieldOffset: Int, inputs: inout _GraphInputs)
    static var _propertyBehaviors: UInt32 { get }
    mutating func update()
}
extension DynamicProperty {
    public static func _makeProperty<V>(in buffer: inout _DynamicPropertyBuffer, container: _GraphValue<V>, fieldOffset: Int, inputs: inout _GraphInputs) {}
    public static var _propertyBehaviors: UInt32 { 0 }
    public mutating func update() {}
}

// MARK: - Transaction

@usableFromInline
@frozen
internal struct PropertyList {
    @usableFromInline internal class Element {}
    @usableFromInline internal var elements: Element?
    @inlinable internal init() { elements = nil }
}

@frozen
public struct Transaction {
    @usableFromInline internal var plist: PropertyList
    @inlinable public init() { plist = PropertyList() }
}

// MARK: - Locations

@usableFromInline
internal class AnyLocationBase {}

@usableFromInline
internal class AnyLocation<Value>: AnyLocationBase {
    func get() -> Value { fatalError("SwiftUI (LogicBridge): abstract location") }
    func set(_ value: Value) {}
    func set(_ value: Value, transaction: Transaction) { set(value) }
}

/// Where a `@State` value lives while its view is on screen.
internal final class _StoredLocation<Value>: AnyLocation<Value> {
    var value: Value
    weak var host: _Host?
    init(_ value: Value, host: _Host) { self.value = value; self.host = host }
    override func get() -> Value { value }
    override func set(_ newValue: Value) {
        value = newValue
        host?.invalidate()
    }
}

internal final class _FunctionalLocation<Value>: AnyLocation<Value> {
    let getter: () -> Value, setter: (Value, Transaction) -> Void
    init(get: @escaping () -> Value, set: @escaping (Value, Transaction) -> Void) { getter = get; setter = set }
    override func get() -> Value { getter() }
    override func set(_ value: Value) { setter(value, _currentTransaction) }
    override func set(_ value: Value, transaction: Transaction) { setter(value, transaction) }
}

internal final class _ConstantLocation<Value>: AnyLocation<Value> {
    let value: Value
    init(_ value: Value) { self.value = value }
    override func get() -> Value { value }
}

// MARK: - State

@frozen
@propertyWrapper
public struct State<Value>: DynamicProperty {
    @usableFromInline internal var _value: Value
    @usableFromInline internal var _location: AnyLocation<Value>?

    public init(wrappedValue value: Value) {
        _value = value
        _location = nil
    }
    public init(initialValue value: Value) {
        _value = value
        _location = nil
    }
    public var wrappedValue: Value {
        get { _location?.get() ?? _value }
        nonmutating set {
            guard let location = _location else {
                _unsupported("write to a @State that is not installed in a view (ignored)")
                return
            }
            location.set(newValue)
        }
    }
    public var projectedValue: Binding<Value> {
        guard let location = _location else { return .constant(_value) }
        return Binding(location: location)
    }
}
extension State where Value: ExpressibleByNilLiteral {
    @inlinable public init() { self.init(wrappedValue: nil) }
}
extension State: _InstallableProperty {
    static func _install(at pointer: UnsafeMutableRawPointer, _ ctx: _Context) {
        let state = pointer.assumingMemoryBound(to: State<Value>.self)
        let initial = state.pointee._value
        state.pointee._location = ctx.host.slot(ctx.path) { _StoredLocation<Value>(initial, host: ctx.host) }
    }
}

// MARK: - Binding

// A primitive control can read a Binding without installing a dynamic
// property. Record functional getters only during synchronous main-thread
// resolution of a selection. Nesting preserves all outer dependencies.
internal final class _SelectionReads {
    static var current: _SelectionReads?
    var checks: [() -> Bool] = []
    var unsupported = false
    func include(_ inner: _SelectionReads) {
        unsupported = unsupported || inner.unsupported
        checks.append(contentsOf: inner.checks)
    }
}

@frozen
@propertyWrapper
@dynamicMemberLookup
public struct Binding<Value> {
    public var transaction: Transaction
    @usableFromInline internal var location: AnyLocation<Value>
    @usableFromInline internal var _value: Value

    internal init(location: AnyLocation<Value>) {
        transaction = _currentTransaction
        self.location = location
        _value = location.get()
    }
    public init(get: @escaping () -> Value, set: @escaping (Value) -> Void) {
        self.init(location: _FunctionalLocation(get: get, set: { value, _ in set(value) }))
    }
    public init(get: @escaping () -> Value, set: @escaping (Value, Transaction) -> Void) {
        self.init(location: _FunctionalLocation(get: get, set: set))
    }
    public static func constant(_ value: Value) -> Binding<Value> { Binding(location: _ConstantLocation(value)) }

    public var wrappedValue: Value {
        get {
            let value = location.get()
            if location is _FunctionalLocation<Value>, Thread.isMainThread,
               let reads = _SelectionReads.current {
                if let source = location as? _FunctionalLocation<Bool>, let flag = value as? Bool {
                    reads.checks.append { source.get() == flag }
                } else {
                    reads.unsupported = true
                }
            }
            return value
        }
        nonmutating set { location.set(newValue, transaction: _currentTransaction._overlaying(transaction)) }
    }
    public var projectedValue: Binding<Value> { self }
    @_alwaysEmitIntoClient public init(projectedValue: Binding<Value>) { self = projectedValue }

    public func animation(_ animation: Animation? = .default) -> Binding<Value> {
        var result = self
        result.transaction.animation = animation
        return result
    }

    public subscript<Subject>(dynamicMember keyPath: WritableKeyPath<Value, Subject>) -> Binding<Subject> {
        let location = self.location
        var result = Binding<Subject>(get: { location.get()[keyPath: keyPath] }, set: { newValue, transaction in
            var value = location.get()
            value[keyPath: keyPath] = newValue
            location.set(value, transaction: transaction)
        })
        result.transaction = transaction
        return result
    }
}
extension Binding: DynamicProperty {}
extension Binding: _InstallableProperty {
    static func _install(at pointer: UnsafeMutableRawPointer, _ ctx: _Context) {
        let binding = pointer.assumingMemoryBound(to: Self.self).pointee
        if binding.location is _FunctionalLocation<Value> { ctx.host.indirectInputs &+= 1 }
    }
}

// MARK: - Observable objects

/// Keeps a view subscribed to an object's `objectWillChange` for as long as the view is on screen.
internal final class _ObjectSubscription {
    var object: AnyObject?
    var cancellable: AnyCancellable?
    var sameSelection: (() -> Bool)?

    func connect<O: ObservableObject>(_ newObject: O, host: _Host) {
        sameSelection = nil
        if object === newObject { return }
        object = newObject
        cancellable = newObject.objectWillChange.sink { [weak host, weak self] _ in
            host?.traceWork("objectWillChange \(O.self)")
            host?.invalidate(from: self)
        }
    }
}

internal protocol _SelectionObserver {}
extension ObservedObject: _SelectionObserver {}

@propertyWrapper
@frozen
public struct ObservedObject<ObjectType: ObservableObject>: DynamicProperty {
    @dynamicMemberLookup
    @frozen
    public struct Wrapper {
        internal let root: ObjectType
        public subscript<Subject>(dynamicMember keyPath: ReferenceWritableKeyPath<ObjectType, Subject>) -> Binding<Subject> {
            let root = self.root
            return Binding<Subject>(get: { root[keyPath: keyPath] }, set: { root[keyPath: keyPath] = $0 })
        }
    }

    @usableFromInline internal var _seed = 0
    public var wrappedValue: ObjectType

    public init(initialValue: ObjectType) { wrappedValue = initialValue }
    public init(wrappedValue: ObjectType) { self.wrappedValue = wrappedValue }
    public var projectedValue: Wrapper { Wrapper(root: wrappedValue) }
}
extension ObservedObject: _InstallableProperty {
    static func _install(at pointer: UnsafeMutableRawPointer, _ ctx: _Context) {
        let object = pointer.assumingMemoryBound(to: ObservedObject<ObjectType>.self).pointee.wrappedValue
        ctx.host.slot(ctx.path) { _ObjectSubscription() }.connect(object, host: ctx.host)
    }
}

@frozen
@propertyWrapper
public struct StateObject<ObjectType: ObservableObject>: DynamicProperty {
    @usableFromInline
    @frozen
    internal enum Storage {
        case initially(() -> ObjectType)
        case object(ObservedObject<ObjectType>)
    }
    @usableFromInline internal var storage: Storage

    @inlinable public init(wrappedValue thunk: @autoclosure @escaping () -> ObjectType) { storage = .initially(thunk) }

    public var wrappedValue: ObjectType {
        switch storage {
        case .initially(let thunk):
            _unsupported("read of a @StateObject that is not installed in a view (a temporary object is made)")
            return thunk()
        case .object(let observed): return observed.wrappedValue
        }
    }
    public var projectedValue: ObservedObject<ObjectType>.Wrapper { ObservedObject<ObjectType>.Wrapper(root: wrappedValue) }
}
internal final class _StateObjectBox<ObjectType: ObservableObject> {
    let object: ObjectType
    let subscription = _ObjectSubscription()
    init(_ object: ObjectType) { self.object = object }
}
extension StateObject: _InstallableProperty {
    static func _install(at pointer: UnsafeMutableRawPointer, _ ctx: _Context) {
        let field = pointer.assumingMemoryBound(to: StateObject<ObjectType>.self)
        let box: _StateObjectBox<ObjectType> = ctx.host.slot(ctx.path) {
            if case .initially(let thunk) = field.pointee.storage { return _StateObjectBox(thunk()) }
            return _StateObjectBox(field.pointee.wrappedValue)
        }
        box.subscription.connect(box.object, host: ctx.host)
        field.pointee.storage = .object(ObservedObject(wrappedValue: box.object))
    }
}

@frozen
@propertyWrapper
public struct EnvironmentObject<ObjectType: ObservableObject>: DynamicProperty {
    @dynamicMemberLookup
    @frozen
    public struct Wrapper {
        internal let root: ObjectType
        public subscript<Subject>(dynamicMember keyPath: ReferenceWritableKeyPath<ObjectType, Subject>) -> Binding<Subject> {
            let root = self.root
            return Binding<Subject>(get: { root[keyPath: keyPath] }, set: { root[keyPath: keyPath] = $0 })
        }
    }

    @usableFromInline internal var _store: ObjectType?
    @usableFromInline internal var _seed: Int = 0

    public var wrappedValue: ObjectType {
        @inlinable get {
            guard let store = _store else { error() }
            return store
        }
    }
    @usableFromInline
    internal func error() -> Never {
        fatalError("No ObservableObject of type \(ObjectType.self) found. A View.environmentObject(_:) for \(ObjectType.self) may be missing as an ancestor of this view.")
    }
    public var projectedValue: Wrapper { Wrapper(root: wrappedValue) }
    public init() {}
}
extension EnvironmentObject: _InstallableProperty {
    static func _install(at pointer: UnsafeMutableRawPointer, _ ctx: _Context) {
        guard let object = ctx.env._objects[ObjectIdentifier(ObjectType.self)] as? ObjectType else { return }
        pointer.assumingMemoryBound(to: EnvironmentObject<ObjectType>.self).pointee._store = object
        ctx.host.slot(ctx.path) { _ObjectSubscription() }.connect(object, host: ctx.host)
    }
}

// Keep the frozen key-path modifier layout when callers specialize the
// opaque result of environmentObject. The slot type selects its object.
internal struct _ObjectSlot<T: ObservableObject>: Hashable {}
extension EnvironmentValues {
    internal subscript<T: ObservableObject>(slot: _ObjectSlot<T>) -> T? {
        get { _objects[ObjectIdentifier(T.self)] as? T }
        set { _objects[ObjectIdentifier(T.self)] = newValue }
    }
}
extension View {
    public func environmentObject<T: ObservableObject>(_ object: T) -> some View {
        modifier(_EnvironmentKeyWritingModifier(keyPath: \EnvironmentValues[_ObjectSlot<T>()], value: Optional(object)))
    }
}

// MARK: - Environment

public protocol EnvironmentKey {
    associatedtype Value
    static var defaultValue: Value { get }
    static func _valuesEqual(_ lhs: Value, _ rhs: Value) -> Bool
}
extension EnvironmentKey {
    public static func _valuesEqual(_ lhs: Value, _ rhs: Value) -> Bool { false }
}
extension EnvironmentKey where Value: Equatable {
    public static func _valuesEqual(_ lhs: Value, _ rhs: Value) -> Bool { lhs == rhs }
}

public enum ControlSize: CaseIterable, Hashable {
    case mini
    case small
    case regular
    case large
    case extraLarge
}

public enum ColorScheme: CaseIterable, Hashable {
    case light
    case dark
}

public struct EnvironmentValues: CustomStringConvertible {
    internal var _values: [ObjectIdentifier: Any] = [:]
    internal var _objects: [ObjectIdentifier: AnyObject] = [:]
    /// Built-in values without dedicated storage, by property name (see Environment.swift).
    internal var _misc: [String: Any] = [:]

    public init() {}

    public subscript<K: EnvironmentKey>(key: K.Type) -> K.Value {
        get { _values[ObjectIdentifier(key)] as? K.Value ?? K.defaultValue }
        set { _values[ObjectIdentifier(key)] = newValue }
    }
    public var description: String { "EnvironmentValues(\(_values.count) values)" }

    // Built-in values. Internal storage, public accessors with SwiftUI's names.
    internal var _font: Font?
    internal var _foregroundColor: Color?
    internal var _accentColor: Color?
    internal var _multilineTextAlignment: TextAlignment = .leading
    internal var _controlSize: ControlSize = .regular
    internal var _isEnabled = true
    internal var _lineLimit: Int?
    internal var _buttonStyle: _AnyButtonStyle?
    internal var _toggleStyle: _AnyToggleStyle?
    internal var _labelStyle: _AnyLabelStyle?
    internal var _labeledContentStyle: _AnyLabeledContentStyle?
    internal var _disclosureGroupStyle: _AnyDisclosureGroupStyle?

    public var font: Font? {
        get { _font }
        set { _font = newValue }
    }
    @usableFromInline internal var foregroundColor: Color? {
        get { _foregroundColor }
        set { _foregroundColor = newValue }
    }
    @usableFromInline internal var accentColor: Color? {
        get { _accentColor }
        set { _accentColor = newValue }
    }
    public var multilineTextAlignment: TextAlignment {
        get { _multilineTextAlignment }
        set { _multilineTextAlignment = newValue }
    }
    public var controlSize: ControlSize {
        get { _controlSize }
        set { _controlSize = newValue }
    }
    public var isEnabled: Bool {
        get { _isEnabled }
        set { _isEnabled = newValue }
    }
    public var lineLimit: Int? {
        get { _lineLimit }
        set { _lineLimit = newValue }
    }
    /// Set by the hosting view from its effective AppKit appearance (or a preferredColorScheme in the tree).
    internal var _colorScheme: ColorScheme = .light
    public var colorScheme: ColorScheme {
        get { _colorScheme }
        set { _colorScheme = newValue }
    }
}

@frozen
@propertyWrapper
public struct Environment<Value>: DynamicProperty {
    @usableFromInline
    @frozen
    internal enum Content {
        case keyPath(KeyPath<EnvironmentValues, Value>)
        case value(Value)
    }
    @usableFromInline internal var content: Content

    @inlinable public init(_ keyPath: KeyPath<EnvironmentValues, Value>) { content = .keyPath(keyPath) }

    @inlinable public var wrappedValue: Value {
        switch content {
        case let .value(value): return value
        case let .keyPath(keyPath): return EnvironmentValues()[keyPath: keyPath]
        }
    }
}
internal final class _EnvironmentKeyPathBox<Value> {
    let keyPath: KeyPath<EnvironmentValues, Value>
    init(_ keyPath: KeyPath<EnvironmentValues, Value>) { self.keyPath = keyPath }
}
extension Environment: _InstallableProperty {
    static func _install(at pointer: UnsafeMutableRawPointer, _ ctx: _Context) {
        let field = pointer.assumingMemoryBound(to: Environment<Value>.self)
        // The key path is kept in the host: after the first pass the field holds the resolved value.
        let box: _EnvironmentKeyPathBox<Value>? = {
            if case .keyPath(let keyPath) = field.pointee.content { return ctx.host.slot(ctx.path) { _EnvironmentKeyPathBox(keyPath) } }
            return ctx.host.slots[ctx.path] as? _EnvironmentKeyPathBox<Value>
        }()
        if let box = box {
            ctx.host.touched.insert(ctx.path)
            field.pointee.content = .value(ctx.env[keyPath: box.keyPath])
        }
    }
}

@frozen
public struct _EnvironmentKeyWritingModifier<Value>: ViewModifier {
    public var keyPath: WritableKeyPath<EnvironmentValues, Value>
    public var value: Value
    @inlinable public init(keyPath: WritableKeyPath<EnvironmentValues, Value>, value: Value) {
        self.keyPath = keyPath
        self.value = value
    }
    public typealias Body = Never
}
extension _EnvironmentKeyWritingModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        var inner = ctx
        inner.env[keyPath: keyPath] = value
        return content(inner)
    }
}

extension View {
    @inlinable public func environment<V>(_ keyPath: WritableKeyPath<EnvironmentValues, V>, _ value: V) -> some View {
        modifier(_EnvironmentKeyWritingModifier(keyPath: keyPath, value: value))
    }
    @inlinable public func font(_ font: Font?) -> some View {
        environment(\.font, font)
    }
    @inlinable public func foregroundColor(_ color: Color?) -> some View {
        environment(\.foregroundColor, color)
    }
    @inlinable public func accentColor(_ accentColor: Color?) -> some View {
        environment(\.accentColor, accentColor)
    }
    @inlinable public func multilineTextAlignment(_ alignment: TextAlignment) -> some View {
        environment(\.multilineTextAlignment, alignment)
    }
    @inlinable public func controlSize(_ controlSize: ControlSize) -> ModifiedContent<Self, _EnvironmentKeyWritingModifier<ControlSize>> {
        modifier(_EnvironmentKeyWritingModifier(keyPath: \.controlSize, value: controlSize))
    }
}
