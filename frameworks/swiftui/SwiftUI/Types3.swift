// LogicBridge SwiftUI: value types that Logic Pro 12's SwiftUI code names in modifier calls (angles, blend modes, the
// option types of scrolling, searching, toolbars, previews ...). Names, cases and stored layouts of the @frozen ones follow
// Apple's public interface, because client code builds them inline. What a type cannot do here is said where it is used
// (Modifiers3.swift), not hidden.
import Foundation
import CoreGraphics
import AppKit

// MARK: - Angle

@frozen
public struct Angle: Hashable, Comparable, Sendable {
    public var radians: Double
    @inlinable public var degrees: Double {
        get { radians * (180.0 / .pi) }
        set { radians = newValue * (.pi / 180.0) }
    }
    @inlinable public init() { radians = 0 }
    @inlinable public init(radians: Double) { self.radians = radians }
    @inlinable public init(degrees: Double) { radians = degrees * (.pi / 180.0) }
    @inlinable public static func radians(_ radians: Double) -> Angle { Angle(radians: radians) }
    @inlinable public static func degrees(_ degrees: Double) -> Angle { Angle(degrees: degrees) }
    @inlinable public static var zero: Angle { Angle() }
    @inlinable public static func < (lhs: Angle, rhs: Angle) -> Bool { lhs.radians < rhs.radians }
    public static func == (lhs: Angle, rhs: Angle) -> Bool { lhs.radians == rhs.radians }
    public func hash(into hasher: inout Hasher) { hasher.combine(radians) }
}
extension Angle: Animatable {
    public typealias AnimatableData = Double
    public var animatableData: Double {
        get { radians }
        set { radians = newValue }
    }
}
extension Angle {
    @inlinable public static func + (lhs: Angle, rhs: Angle) -> Angle { Angle(radians: lhs.radians + rhs.radians) }
    @inlinable public static func - (lhs: Angle, rhs: Angle) -> Angle { Angle(radians: lhs.radians - rhs.radians) }
    @inlinable public static func * (lhs: Angle, rhs: Double) -> Angle { Angle(radians: lhs.radians * rhs) }
    @inlinable public static func * (lhs: Double, rhs: Angle) -> Angle { Angle(radians: lhs * rhs.radians) }
    @inlinable public static func / (lhs: Angle, rhs: Double) -> Angle { Angle(radians: lhs.radians / rhs) }
    @inlinable public static prefix func - (angle: Angle) -> Angle { Angle(radians: -angle.radians) }
    @inlinable public static func += (lhs: inout Angle, rhs: Angle) { lhs = lhs + rhs }
    @inlinable public static func -= (lhs: inout Angle, rhs: Angle) { lhs = lhs - rhs }
}

// MARK: - Drawing options

public enum BlendMode: Hashable, Sendable {
    case normal, multiply, screen, overlay, darken, lighten, colorDodge, colorBurn, softLight, hardLight, difference,
         exclusion, hue, saturation, color, luminosity, sourceAtop, destinationOver, destinationOut, plusDarker, plusLighter
}

public enum ColorRenderingMode: Hashable, Sendable {
    case nonLinear, linear, extendedLinear
}

public struct RedactionReasons: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let placeholder = RedactionReasons(rawValue: 1 << 0)
    public static let privacy = RedactionReasons(rawValue: 1 << 1)
    public static let invalidated = RedactionReasons(rawValue: 1 << 2)
}

public struct SymbolVariants: Hashable, Sendable {
    internal var bits: Int
    public static let none = SymbolVariants(bits: 0)
    public static let circle = SymbolVariants(bits: 1)
    public static let square = SymbolVariants(bits: 2)
    public static let rectangle = SymbolVariants(bits: 4)
    public static let fill = SymbolVariants(bits: 8)
    public static let slash = SymbolVariants(bits: 16)
    public var circle: SymbolVariants { SymbolVariants(bits: bits | 1) }
    public var square: SymbolVariants { SymbolVariants(bits: bits | 2) }
    public var rectangle: SymbolVariants { SymbolVariants(bits: bits | 4) }
    public var fill: SymbolVariants { SymbolVariants(bits: bits | 8) }
    public var slash: SymbolVariants { SymbolVariants(bits: bits | 16) }
    public func contains(_ other: SymbolVariants) -> Bool { bits & other.bits == other.bits }
}

/// A Metal shader function with its arguments (run by `colorEffect`, see _ShadedElement).
public struct Shader: Equatable, Sendable {
    internal var name: String
    internal var library: String?   // the bundle that has the library; nil: the program's own
    internal var arguments: [Argument]
    internal init(name: String, library: String?, arguments: [Argument]) { self.name = name; self.library = library; self.arguments = arguments }
}

@usableFromInline
internal final class AnyTransitionBox {
    let name: String
    init(_ name: String) { self.name = name }
}
/// How a view enters and leaves. Views appear and disappear at once in this runtime; the value only records the request.
@frozen
public struct AnyTransition {
    @usableFromInline internal let box: AnyTransitionBox
    internal init(name: String) { box = AnyTransitionBox(name) }
    public static let identity = AnyTransition(name: "identity")
    public static let opacity = AnyTransition(name: "opacity")
    public static var slide: AnyTransition { AnyTransition(name: "slide") }
    public static var scale: AnyTransition { AnyTransition(name: "scale") }
    public static func scale(scale: CGFloat, anchor: UnitPoint = .center) -> AnyTransition { AnyTransition(name: "scale") }
    public static func move(edge: Edge) -> AnyTransition { AnyTransition(name: "move") }
    public static func offset(_ offset: CGSize) -> AnyTransition { AnyTransition(name: "offset") }
    public static func offset(x: CGFloat = 0, y: CGFloat = 0) -> AnyTransition { AnyTransition(name: "offset") }
    public static func asymmetric(insertion: AnyTransition, removal: AnyTransition) -> AnyTransition { insertion }
    public func combined(with other: AnyTransition) -> AnyTransition { self }
    public func animation(_ animation: Animation?) -> AnyTransition { self }
}

// MARK: - Scrolling, searching, navigation options

public struct ScrollIndicatorVisibility: Equatable, Sendable {
    internal var raw: Int
    public static var automatic: ScrollIndicatorVisibility { ScrollIndicatorVisibility(raw: 0) }
    public static var visible: ScrollIndicatorVisibility { ScrollIndicatorVisibility(raw: 1) }
    public static var hidden: ScrollIndicatorVisibility { ScrollIndicatorVisibility(raw: 2) }
    public static var never: ScrollIndicatorVisibility { ScrollIndicatorVisibility(raw: 3) }
}

public struct ScrollBounceBehavior: Sendable {
    internal var raw: Int
    public static var automatic: ScrollBounceBehavior { ScrollBounceBehavior(raw: 0) }
    public static var always: ScrollBounceBehavior { ScrollBounceBehavior(raw: 1) }
    public static var basedOnSize: ScrollBounceBehavior { ScrollBounceBehavior(raw: 2) }
}

public enum ScrollPhase: Equatable, Sendable {
    case idle, tracking, interacting, decelerating, animating
    public var isScrolling: Bool { self != .idle }
}

public struct ScrollGeometry: Equatable, Sendable {
    public var contentOffset: CGPoint
    public var contentSize: CGSize
    public var contentInsets: EdgeInsets
    public var containerSize: CGSize
    /// R526: public, as in Apple's interface (replaces the synthesized internal memberwise initialiser).
    public init(contentOffset: CGPoint, contentSize: CGSize, contentInsets: EdgeInsets, containerSize: CGSize) {
        self.contentOffset = contentOffset
        self.contentSize = contentSize
        self.contentInsets = contentInsets
        self.containerSize = containerSize
    }
    public var visibleRect: CGRect { CGRect(origin: contentOffset, size: containerSize) }
    public var bounds: CGRect { CGRect(origin: contentOffset, size: containerSize) }
    public static func == (a: ScrollGeometry, b: ScrollGeometry) -> Bool {
        a.contentOffset == b.contentOffset && a.contentSize == b.contentSize && a.containerSize == b.containerSize
    }
}

public struct ScrollPhaseChangeContext {
    public var geometry: ScrollGeometry
    public var velocity: CGVector?
}

public struct ScrollPosition: Equatable {
    private var idType: ObjectIdentifier?
    public private(set) var edge: Edge?
    // A one-axis target leaves the other axis unconstrained.
    public private(set) var x: CGFloat?
    public private(set) var y: CGFloat?
    public var point: CGPoint? {
        guard let x, let y else { return nil }
        return CGPoint(x: x, y: y)
    }
    public init() {}
    public init<ID: Hashable & Sendable>(idType: ID.Type) {
        self.idType = ObjectIdentifier(idType)
    }
    public init<ID: Hashable & Sendable>(idType: ID.Type, edge: Edge) {
        self.init(idType: idType)
        self.edge = edge
    }
    public init(edge: Edge) { self.edge = edge }
    public init(point: CGPoint) { x = point.x; y = point.y }
    public mutating func scrollTo(edge: Edge) { self.edge = edge; x = nil; y = nil }
    public mutating func scrollTo(point: CGPoint) { x = point.x; y = point.y; edge = nil }
    public mutating func scrollTo(y: CGFloat) { self.y = y; x = nil; edge = nil }
}

public struct ContentMarginPlacement {
    internal var raw: Int
    public static var automatic: ContentMarginPlacement { ContentMarginPlacement(raw: 0) }
    public static var scrollContent: ContentMarginPlacement { ContentMarginPlacement(raw: 1) }
    public static var scrollIndicators: ContentMarginPlacement { ContentMarginPlacement(raw: 2) }
}

public struct SearchFieldPlacement: Sendable {
    internal var raw: Int
    public static let automatic = SearchFieldPlacement(raw: 0)
    public static let toolbar = SearchFieldPlacement(raw: 1)
    public static let sidebar = SearchFieldPlacement(raw: 2)
}

public struct SubmitTriggers: OptionSet, Sendable {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }
    public static let text = SubmitTriggers(rawValue: 1 << 0)
    public static let search = SubmitTriggers(rawValue: 1 << 1)
}

public struct ButtonRepeatBehavior: Hashable, Sendable {
    internal var raw: Int
    public static let automatic = ButtonRepeatBehavior(raw: 0)
    public static let enabled = ButtonRepeatBehavior(raw: 1)
    public static let disabled = ButtonRepeatBehavior(raw: 2)
}

public struct InterfaceOrientation: Hashable, Sendable {
    internal var raw: Int
    public static let portrait = InterfaceOrientation(raw: 0)
    public static let portraitUpsideDown = InterfaceOrientation(raw: 1)
    public static let landscapeLeft = InterfaceOrientation(raw: 2)
    public static let landscapeRight = InterfaceOrientation(raw: 3)
}

public struct KeyboardShortcut: Sendable {
    public var key: KeyEquivalent
    public var modifiers: EventModifiers
    public init(_ key: KeyEquivalent, modifiers: EventModifiers = .command) { self.key = key; self.modifiers = modifiers }
    public static let defaultAction = KeyboardShortcut(.return, modifiers: [])
    public static let cancelAction = KeyboardShortcut(.escape, modifiers: [])
}

@frozen
public enum HoverPhase: Equatable, Sendable {
    case active(CGPoint)
    case ended
}

@frozen
public struct MatchedGeometryProperties: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let position = MatchedGeometryProperties(rawValue: 1 << 0)
    public static let size = MatchedGeometryProperties(rawValue: 1 << 1)
    public static let frame: MatchedGeometryProperties = [.position, .size]
}

@frozen @propertyWrapper
public struct Namespace: DynamicProperty, Sendable {
    @usableFromInline internal var id: Int
    @inlinable public init() { id = 0 }
    public var wrappedValue: Namespace.ID { Namespace.ID(id: id == 0 ? Int(bitPattern: ObjectIdentifier(_NamespaceToken.shared)) : id) }
    @frozen public struct ID: Hashable, Sendable {
        internal let id: Int
    }
}
internal final class _NamespaceToken { static let shared = _NamespaceToken() }
/// R565: every view has a namespace of its own (two segmented controls count their parts the same way).
extension Namespace: _InstallableProperty {
    static func _install(at pointer: UnsafeMutableRawPointer, _ ctx: _Context) {
        let token: _NamespaceToken = ctx.host.slot(ctx.path) { _NamespaceToken() }
        pointer.assumingMemoryBound(to: Namespace.self).pointee.id = Int(bitPattern: ObjectIdentifier(token))
    }
}

// MARK: - Coordinate spaces

public protocol CoordinateSpaceProtocol {
    var coordinateSpace: CoordinateSpace { get }
}
public struct NamedCoordinateSpace: CoordinateSpaceProtocol, Equatable {
    internal var name: AnyHashable
    public var coordinateSpace: CoordinateSpace { .named(name) }
}
public struct LocalCoordinateSpace: CoordinateSpaceProtocol {
    public init() {}
    public var coordinateSpace: CoordinateSpace { .local }
}
public struct GlobalCoordinateSpace: CoordinateSpaceProtocol {
    public init() {}
    public var coordinateSpace: CoordinateSpace { .global }
}
internal enum _ScrollSpaceName: Hashable { case viewport, horizontal, vertical }
extension CoordinateSpaceProtocol where Self == NamedCoordinateSpace {
    public static var scrollView: NamedCoordinateSpace { .named(_ScrollSpaceName.viewport) }
    public static func scrollView(axis: Axis) -> NamedCoordinateSpace {
        .named(axis == .horizontal ? _ScrollSpaceName.horizontal : _ScrollSpaceName.vertical)
    }
    public static func named(_ name: some Hashable) -> NamedCoordinateSpace { NamedCoordinateSpace(name: AnyHashable(name)) }
}
extension CoordinateSpaceProtocol where Self == LocalCoordinateSpace {
    public static var local: LocalCoordinateSpace { LocalCoordinateSpace() }
}
extension CoordinateSpaceProtocol where Self == GlobalCoordinateSpace {
    public static var global: GlobalCoordinateSpace { GlobalCoordinateSpace() }
}

// MARK: - Accessibility

public enum AccessibilityAdjustmentDirection: Hashable, Sendable {
    case increment, decrement
}

// (R562: Logic copies these fields itself, in this order: the technologies, the value, where it is kept, the value to go back to. With one field
// here instead a view that has one crashed when it was copied: the label of the Session Player's switches.)
@propertyWrapper @frozen
public struct AccessibilityFocusState<Value: Hashable>: DynamicProperty {
    @propertyWrapper @frozen
    public struct Binding {
        @usableFromInline internal var binding: SwiftUI.Binding<Value>
        internal init(binding: SwiftUI.Binding<Value>) { self.binding = binding }
        public var wrappedValue: Value {
            get { binding.wrappedValue }
            nonmutating set { binding.wrappedValue = newValue }
        }
        public var projectedValue: AccessibilityFocusState<Value>.Binding { self }
    }
    @usableFromInline internal let technologies: AccessibilityTechnologies?
    @usableFromInline internal var value: Value
    @usableFromInline internal var location: AnyLocation<Value>?
    @usableFromInline internal var resetValue: Value
    public var wrappedValue: Value {
        get { location?.get() ?? value }
        nonmutating set { location?.set(newValue) }
    }
    public var projectedValue: AccessibilityFocusState<Value>.Binding {
        if let location = location { return Binding(binding: SwiftUI.Binding(location: location)) }
        let value = self.value
        return Binding(binding: SwiftUI.Binding(get: { value }, set: { _ in }))
    }
    internal init(value: Value) { technologies = nil; self.value = value; location = nil; resetValue = value }
    public init() where Value == Bool { self.init(value: false) }
    public init<T>() where Value == T?, T: Hashable { self.init(value: nil) }
}
extension AccessibilityFocusState: _InstallableProperty {
    static func _install(at pointer: UnsafeMutableRawPointer, _ ctx: _Context) {
        let state = pointer.assumingMemoryBound(to: AccessibilityFocusState<Value>.self)
        let initial = state.pointee.value
        state.pointee.location = ctx.host.slot(ctx.path) { _StoredLocation<Value>(initial, host: ctx.host, path: ctx.path) }
    }
}

// MARK: - Alerts

public struct Alert {
    public struct Button {
        internal var label: Text
        internal var action: (() -> Void)?
        internal var kind: Int
        public static func `default`(_ label: Text, action: (() -> Void)? = {}) -> Alert.Button { Button(label: label, action: action, kind: 0) }
        public static func cancel(_ label: Text, action: (() -> Void)? = {}) -> Alert.Button { Button(label: label, action: action, kind: 1) }
        public static func cancel(_ action: (() -> Void)? = {}) -> Alert.Button { Button(label: Text("Cancel"), action: action, kind: 1) }
        public static func destructive(_ label: Text, action: (() -> Void)? = {}) -> Alert.Button { Button(label: label, action: action, kind: 2) }
    }
    internal var title: Text
    internal var message: Text?
    internal var primary: Button?
    internal var secondary: Button?
    public init(title: Text, message: Text? = nil, dismissButton: Alert.Button? = nil) {
        self.title = title; self.message = message; primary = dismissButton
    }
    public init(title: Text, message: Text? = nil, primaryButton: Alert.Button, secondaryButton: Alert.Button) {
        self.title = title; self.message = message; primary = primaryButton; secondary = secondaryButton
    }
}

// MARK: - Keyframes, placeholders

/// The view a modifier closure receives in place of the view being modified.
public struct PlaceholderContentView<Value>: View {
    internal let resolve: (_Context) -> [_Element]
    internal init(_ base: Value) where Value: View { resolve = { _resolveView(base, $0) } }
    internal init(resolve: @escaping (_Context) -> [_Element]) { self.resolve = resolve }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension PlaceholderContentView: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { resolve(ctx) }
}

public protocol Keyframes<Value> {
    associatedtype Value
}

// Desktop metrics are expressed in points. Backing scale is applied by the host,
// not here. Keep the text style so custom text-size policies can be diagnosed.
@propertyWrapper
public struct ScaledMetric<Value: BinaryFloatingPoint>: DynamicProperty {
    private let baseline: Value
    private let style: Font.TextStyle
    public init(wrappedValue: Value) { self.init(wrappedValue: wrappedValue, relativeTo: .body) }
    public init(wrappedValue: Value, relativeTo style: Font.TextStyle) {
        self.baseline = wrappedValue
        self.style = style
    }
    public var wrappedValue: Value {
        if Environment(\.dynamicTypeSize).wrappedValue != .large {
            _unsupported("ScaledMetric relative to \(style) at a nondefault dynamic type size")
        }
        return baseline
    }
}
