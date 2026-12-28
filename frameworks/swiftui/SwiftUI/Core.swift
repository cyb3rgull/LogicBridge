// LogicBridge SwiftUI — Core.swift
// The public shape of a view: View, ViewBuilder, the structural view types and ViewModifier.
//
// This module is LogicBridge's own implementation of the SwiftUI interface that Logic Pro was compiled against.
// Public names, generic signatures and the stored layout of `@frozen` types follow Apple's SwiftUI.swiftinterface
// (cross-checked against OpenSwiftUI, MIT, github.com/OpenSwiftUIProject/OpenSwiftUI) because client code has them
// compiled in. Everything behind that surface (how views are resolved, laid out and drawn; see Engine.swift) is
// LogicBridge's own, much simpler design: there is no attribute graph. The underscored graph types below exist only
// because protocol requirements mention them; they carry no data.
@_spi(Reflection) import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import AppKit
import Combine

// MARK: - Graph placeholder types (named by protocol requirements; unused by this implementation)

public struct _GraphValue<Value> { @usableFromInline init() {} }
public struct _Graph { @usableFromInline init() {} }
public struct _GraphInputs { @usableFromInline init() {} }
public struct _ViewInputs { @usableFromInline init() {} }
public struct _ViewOutputs { @usableFromInline init() {} }
public struct _ViewListInputs { @usableFromInline init() {} }
public struct _ViewListOutputs { @usableFromInline init() {} }
public struct _ViewListCountInputs { @usableFromInline init() {} }
public struct _DynamicPropertyBuffer { @usableFromInline init() {} }

// MARK: - View

public protocol View {
    static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs
    static func _makeViewList(view: _GraphValue<Self>, inputs: _ViewListInputs) -> _ViewListOutputs
    static func _viewListCount(inputs: _ViewListCountInputs) -> Int?
    associatedtype Body: View
    @ViewBuilder var body: Body { get }
}

extension View {
    public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs { _ViewOutputs() }
    public static func _makeViewList(view: _GraphValue<Self>, inputs: _ViewListInputs) -> _ViewListOutputs { _ViewListOutputs() }
    public static func _viewListCount(inputs: _ViewListCountInputs) -> Int? { nil }
}

extension Never: View {
    public typealias Body = Never
    public var body: Never { fatalError() }
}

/// Views this module resolves itself (their `body` is never asked for).
internal protocol _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element]
    /// The view lies at `place`, inside `owner`, which keeps it there as long as it is referred to. Views that hold
    /// other views pass these on by their place.
    static func _resolve(at place: UnsafeRawPointer, in owner: AnyObject, _ ctx: _Context) -> [_Element]
    static var _holdsViews: Bool { get }
}
extension _PrimitiveView {
    static func _resolve(at place: UnsafeRawPointer, in owner: AnyObject, _ ctx: _Context) -> [_Element] {
        place.assumingMemoryBound(to: Self.self).pointee._resolve(ctx)
    }
    static var _holdsViews: Bool { false }
}
/// A view value at a fixed address.
internal final class _Kept<V> {
    var value: V
    init(_ value: V) { self.value = value }
}

@usableFromInline
internal func _primitiveBody(_ type: Any.Type) -> Never {
    fatalError("SwiftUI (LogicBridge): body of primitive view \(type) was requested")
}

// MARK: - ViewBuilder

@resultBuilder
public struct ViewBuilder {
    @_alwaysEmitIntoClient public static func buildExpression<Content: View>(_ content: Content) -> Content { content }
    @_alwaysEmitIntoClient public static func buildBlock() -> EmptyView { EmptyView() }
    @_alwaysEmitIntoClient public static func buildBlock<Content: View>(_ content: Content) -> Content { content }
    @_alwaysEmitIntoClient public static func buildIf<Content: View>(_ content: Content?) -> Content? { content }
    @_alwaysEmitIntoClient public static func buildEither<T: View, F: View>(first: T) -> _ConditionalContent<T, F> {
        _ConditionalContent<T, F>(storage: .trueContent(first))
    }
    @_alwaysEmitIntoClient public static func buildEither<T: View, F: View>(second: F) -> _ConditionalContent<T, F> {
        _ConditionalContent<T, F>(storage: .falseContent(second))
    }
    @_alwaysEmitIntoClient public static func buildLimitedAvailability<Content: View>(_ content: Content) -> AnyView { AnyView(content) }
    @_alwaysEmitIntoClient public static func buildBlock<C0: View, C1: View>(_ c0: C0, _ c1: C1) -> TupleView<(C0, C1)> { TupleView((c0, c1)) }
    @_alwaysEmitIntoClient public static func buildBlock<C0: View, C1: View, C2: View>(_ c0: C0, _ c1: C1, _ c2: C2) -> TupleView<(C0, C1, C2)> { TupleView((c0, c1, c2)) }
    @_alwaysEmitIntoClient public static func buildBlock<C0: View, C1: View, C2: View, C3: View>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3) -> TupleView<(C0, C1, C2, C3)> { TupleView((c0, c1, c2, c3)) }
    @_alwaysEmitIntoClient public static func buildBlock<C0: View, C1: View, C2: View, C3: View, C4: View>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4) -> TupleView<(C0, C1, C2, C3, C4)> { TupleView((c0, c1, c2, c3, c4)) }
    @_alwaysEmitIntoClient public static func buildBlock<C0: View, C1: View, C2: View, C3: View, C4: View, C5: View>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4, _ c5: C5) -> TupleView<(C0, C1, C2, C3, C4, C5)> { TupleView((c0, c1, c2, c3, c4, c5)) }
}

// MARK: - Structural views

@frozen
public struct EmptyView: View {
    @inlinable public init() {}
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension EmptyView: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { [] }
}

private var _tupleParts: [ObjectIdentifier: [(offset: Int, type: Any.Type)]] = [:]
private func _parts(_ type: Any.Type) -> [(offset: Int, type: Any.Type)] {
    let id = ObjectIdentifier(type), main = Thread.isMainThread
    if main, let known = _tupleParts[id] { return known }
    var parts: [(offset: Int, type: Any.Type)] = []
    // A tuple is read from its metadata (kind 0x301): count, labels, then type and offset of each part.
    let words = unsafeBitCast(type, to: UnsafePointer<UInt>.self)
    if words[0] == 0x301 {
        for i in 0..<Int(words[1]) { parts.append((Int(words[4 + 2 * i]), unsafeBitCast(words[3 + 2 * i], to: Any.Type.self))) }
    } else { parts = [(0, type)] }
    if main { _tupleParts[id] = parts }
    return parts
}

@frozen
public struct TupleView<T>: View {
    public var value: T
    @inlinable public init(_ value: T) { self.value = value }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension TupleView: _PrimitiveView {
    static var _holdsViews: Bool { true }
    static func _resolve(at place: UnsafeRawPointer, in owner: AnyObject, _ ctx: _Context) -> [_Element] {
        var out: [_Element] = []
        var index = 0
        func open<V: View>(_ type: V.Type, _ offset: Int) { out += _resolveView(type, at: place + offset, in: owner, ctx.child(index)) }
        for part in _parts(T.self) {
            if let type = part.type as? any View.Type { open(type, part.offset) }
            else { _unsupported("TupleView element of type \(part.type) is not a View") }
            index += 1
        }
        return out
    }
    func _resolve(_ ctx: _Context) -> [_Element] {
        var out: [_Element] = []
        var index = 0
        for child in Mirror(reflecting: value).children {
            if let view = child.value as? any View {
                out += _resolveAny(view, ctx.child(index))
            } else {
                _unsupported("TupleView element of type \(type(of: child.value)) is not a View")
            }
            index += 1
        }
        return out
    }
}

@frozen
public struct _ConditionalContent<TrueContent, FalseContent> {
    @frozen
    public enum Storage {
        case trueContent(TrueContent)
        case falseContent(FalseContent)
    }
    public let storage: Storage
}
extension _ConditionalContent: View where TrueContent: View, FalseContent: View {
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
    @usableFromInline
    init(storage: Storage) { self.storage = storage }
}
extension _ConditionalContent: _PrimitiveView where TrueContent: View, FalseContent: View {
    func _resolve(_ ctx: _Context) -> [_Element] {
        switch storage {
        case .trueContent(let view): return _resolveView(view, ctx.child(0))
        case .falseContent(let view): return _resolveView(view, ctx.child(1))
        }
    }
}

extension Optional: View where Wrapped: View {
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension Optional: _PrimitiveView where Wrapped: View {
    func _resolve(_ ctx: _Context) -> [_Element] {
        switch self {
        case .some(let view): return _resolveView(view, ctx.child(0))
        case .none: return []
        }
    }
}

@frozen
public struct Group<Content> {
    @usableFromInline internal var content: Content
}
extension Group: View where Content: View {
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
    @inlinable public init(@ViewBuilder content: () -> Content) { self.content = content() }
}
extension Group: _PrimitiveView where Content: View {
    func _resolve(_ ctx: _Context) -> [_Element] { _resolveView(content, ctx.child(0)) }
    static var _holdsViews: Bool { true }
    static func _resolve(at place: UnsafeRawPointer, in owner: AnyObject, _ ctx: _Context) -> [_Element] {
        let me = UnsafeMutablePointer(mutating: place.assumingMemoryBound(to: Self.self))
        return _resolveView(Content.self, at: withUnsafeMutablePointer(to: &me.pointee.content) { UnsafeRawPointer($0) }, in: owner, ctx.child(0))
    }
}

// MARK: - AnyView

@usableFromInline
internal class AnyViewStorageBase {
    func resolve(_ ctx: _Context) -> [_Element] { [] }
    var typeID: ObjectIdentifier { ObjectIdentifier(AnyViewStorageBase.self) }
    func isSame(as other: AnyViewStorageBase) -> Bool { self === other }
}

internal final class _AnyViewStorage<V: View>: AnyViewStorageBase {
    let view: V
    init(_ view: V) { self.view = view }
    override func resolve(_ ctx: _Context) -> [_Element] { _resolveView(view, ctx) }
    override var typeID: ObjectIdentifier { ObjectIdentifier(V.self) }
    override func isSame(as other: AnyViewStorageBase) -> Bool {
        guard let o = other as? _AnyViewStorage<V> else { return false }
        return o === self || _Same.value(view, o.view)
    }
}

@frozen
public struct AnyView: View {
    @usableFromInline internal var storage: AnyViewStorageBase
    public init<V: View>(_ view: V) {
        if let any = view as? AnyView { storage = any.storage } else { storage = _AnyViewStorage(view) }
    }
    @_alwaysEmitIntoClient public init<V: View>(erasing view: V) { self.init(view) }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension AnyView: _PrimitiveView {
    // The child path includes the erased type, so state does not carry over when the type changes.
    func _resolve(_ ctx: _Context) -> [_Element] { storage.resolve(ctx.child(storage.typeID.hashValue)) }
}

// MARK: - ViewModifier

public protocol ViewModifier {
    static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs, body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs
    static func _makeViewList(modifier: _GraphValue<Self>, inputs: _ViewListInputs, body: @escaping (_Graph, _ViewListInputs) -> _ViewListOutputs) -> _ViewListOutputs
    static func _viewListCount(inputs: _ViewListCountInputs, body: (_ViewListCountInputs) -> Int?) -> Int?
    associatedtype Body: View
    @ViewBuilder func body(content: Content) -> Body
    typealias Content = _ViewModifier_Content<Self>
}

extension ViewModifier {
    public static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs, body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs { _ViewOutputs() }
    public static func _makeViewList(modifier: _GraphValue<Self>, inputs: _ViewListInputs, body: @escaping (_Graph, _ViewListInputs) -> _ViewListOutputs) -> _ViewListOutputs { _ViewListOutputs() }
    public static func _viewListCount(inputs: _ViewListCountInputs, body: (_ViewListCountInputs) -> Int?) -> Int? { nil }
}

extension ViewModifier where Body == Never {
    public func body(content: Content) -> Never { _primitiveBody(Self.self) }
    public static func _viewListCount(inputs: _ViewListCountInputs, body: (_ViewListCountInputs) -> Int?) -> Int? { nil }
}

/// Modifiers this module resolves itself.
internal protocol _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element]
    static func _resolve(at place: UnsafeRawPointer, content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element]
}
extension _PrimitiveModifier {
    static func _resolve(at place: UnsafeRawPointer, content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        place.assumingMemoryBound(to: Self.self).pointee._resolve(content: content, ctx)
    }
}

/// The placeholder a custom modifier's `body(content:)` receives for the view it modifies.
public struct _ViewModifier_Content<Modifier: ViewModifier>: View {
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
    internal init() {}
}
extension _ViewModifier_Content: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        guard let content = ctx.modifierContent[ObjectIdentifier(Modifier.self)] else {
            _unsupported("content of modifier \(Modifier.self) requested outside its body")
            return []
        }
        // The nodes between here and the modifier show something their values do not tell.
        var node = _activeNode
        while let n = node, n !== content.from { n.showsContent = true; node = n.parent }
        // The content sees the context of the place it is used in, minus this modifier's own entry.
        var inner = ctx
        inner.modifierContent[ObjectIdentifier(Modifier.self)] = nil
        return content.resolve(inner)
    }
}

@frozen
public struct ModifiedContent<Content, Modifier> {
    public var content: Content
    public var modifier: Modifier
    @inlinable public init(content: Content, modifier: Modifier) {
        self.content = content
        self.modifier = modifier
    }
}
extension ModifiedContent: View where Content: View, Modifier: ViewModifier {
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension ModifiedContent: _PrimitiveView where Content: View, Modifier: ViewModifier {
    func _resolve(_ ctx: _Context) -> [_Element] {
        let content = self.content
        return _resolveModifier(modifier, content: { _resolveView(content, $0.child(0)) }, ctx)
    }
    static var _holdsViews: Bool { true }
    static func _resolve(at place: UnsafeRawPointer, in owner: AnyObject, _ ctx: _Context) -> [_Element] {
        let me = UnsafeMutablePointer(mutating: place.assumingMemoryBound(to: Self.self))
        let inner = withUnsafeMutablePointer(to: &me.pointee.content) { UnsafeRawPointer($0) }
        return _resolveModifier(me.pointee.modifier, content: { [owner] in _resolveView(Content.self, at: inner, in: owner, $0.child(0)) }, ctx)
    }
}
extension ModifiedContent: ViewModifier where Content: ViewModifier, Modifier: ViewModifier {
    public typealias Body = Never
}
extension ModifiedContent: _PrimitiveModifier where Content: ViewModifier, Modifier: ViewModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let inner = self.content
        return _resolveModifier(modifier, content: { _resolveModifier(inner, content: content, $0.child(0)) }, ctx)
    }
}

extension View {
    @inlinable public func modifier<T>(_ modifier: T) -> ModifiedContent<Self, T> {
        ModifiedContent(content: self, modifier: modifier)
    }
}
extension ViewModifier {
    @inlinable public func concat<T>(_ modifier: T) -> ModifiedContent<Self, T> {
        ModifiedContent(content: self, modifier: modifier)
    }
}

@frozen
public struct EmptyModifier: ViewModifier {
    public static let identity = EmptyModifier()
    @inlinable public init() {}
    public typealias Body = Never
}
extension EmptyModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] { content(ctx) }
}

// MARK: - ForEach

public struct ForEach<Data: RandomAccessCollection, ID: Hashable, Content> {
    public var data: Data
    public var content: (Data.Element) -> Content
    internal var id: (Data.Element) -> ID
}
extension ForEach: View where Content: View {
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension ForEach where ID == Data.Element.ID, Content: View, Data.Element: Identifiable {
    public init(_ data: Data, @ViewBuilder content: @escaping (Data.Element) -> Content) {
        self.data = data
        self.content = content
        self.id = { $0.id }
    }
}
extension ForEach where Content: View {
    public init(_ data: Data, id: KeyPath<Data.Element, ID>, @ViewBuilder content: @escaping (Data.Element) -> Content) {
        self.data = data
        self.content = content
        self.id = { $0[keyPath: id] }
    }
}
extension ForEach where Data == Range<Int>, ID == Int, Content: View {
    public init(_ data: Range<Int>, @ViewBuilder content: @escaping (Int) -> Content) {
        self.data = data
        self.content = content
        self.id = { $0 }
    }
}
extension ForEach: _PrimitiveView where Content: View {
    func _resolve(_ ctx: _Context) -> [_Element] {
        var out: [_Element] = []
        for element in data {
            // The element's identity, not its position, names its place in the tree: state follows the element.
            let identity = id(element), made = _resolveView(content(element), ctx.child(identity.hashValue))
            // What has no tag of its own stands for its element's identity in a picker or a list.
            for one in made where one.traits[_forEachTraitID] == nil { one.traits[_forEachTraitID] = AnyHashable(identity) }
            out += made
        }
        return out
    }
}
