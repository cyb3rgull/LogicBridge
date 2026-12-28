// LogicBridge SwiftUI — Navigation.swift
// NavigationStack, NavigationLink, window titles and toolbars. As in SwiftUI on macOS, toolbar content goes into the
// window's NSToolbar (each item is an AppKit toolbar item hosting its SwiftUI content) and navigationTitle sets the
// window title. Public names and signatures follow Apple's interface because Logic Pro's code calls them.
import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import AppKit

// MARK: - Navigation

public struct NavigationPath: Equatable {
    internal var _items: [AnyHashable] = []
    public init() {}
    public var count: Int { _items.count }
    public var isEmpty: Bool { _items.isEmpty }
    public mutating func append<V: Hashable>(_ value: V) { _items.append(AnyHashable(value)) }
    public mutating func removeLast(_ k: Int = 1) { _items.removeLast(k) }
}

internal final class _NavigationSlot {
    var stack: [AnyView] = []
    var values: [AnyHashable] = []
}
internal struct _NavigationPushKey: EnvironmentKey {
    static var defaultValue: ((AnyView) -> Void)? { nil }
}

// A registry belongs to one resolution of one stack. Modifiers can register
// destinations on siblings. Never keep captured view state across updates.
internal final class _NavigationRoutes {
    var builders: [ObjectIdentifier: (Any) -> AnyView?] = [:]
    var append: ((AnyHashable) -> Void)?
    func destination(_ key: AnyHashable) -> AnyView? {
        builders[ObjectIdentifier(type(of: key.base))]?(key.base)
    }
}
internal struct _NavigationRoutesKey: EnvironmentKey {
    static var defaultValue: _NavigationRoutes? { nil }
}
internal struct _NavigationDestination<D: Hashable, C: View>: ViewModifier, _PrimitiveModifier {
    let destination: (D) -> C
    typealias Body = Never
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let routes = ctx.env[_NavigationRoutesKey.self]
        let key = ObjectIdentifier(D.self)
        if routes?.builders[key] == nil {
            routes?.builders[key] = { value in
                guard let typed = value as? D else { return nil }
                return AnyView(destination(typed))
            }
        }
        return content(ctx)
    }
}

public struct NavigationStack<Data, Root: View>: View {
    internal var root: Root
    internal var readPath: (() -> [AnyHashable])?
    internal var addValue: ((AnyHashable) -> Void)?
    internal var removeValue: (() -> Void)?
    public init(@ViewBuilder root: () -> Root) where Data == NavigationPath { self.root = root() }
    public init(path: Binding<Data>, @ViewBuilder root: () -> Root)
    where Data: MutableCollection & RandomAccessCollection & RangeReplaceableCollection, Data.Element: Hashable {
        self.root = root()
        readPath = { path.wrappedValue.map { AnyHashable($0) } }
        addValue = { value in
            guard let item = value.base as? Data.Element else { return }
            path.wrappedValue.append(item)
        }
        removeValue = {
            if !path.wrappedValue.isEmpty { path.wrappedValue.removeLast() }
        }
    }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension NavigationStack: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        let host = ctx.host
        let slot: _NavigationSlot = host.slot(ctx.path) { _NavigationSlot() }
        var inner = ctx
        inner.env[_NavigationPushKey.self] = { [weak slot, host = host.ref] view in
            slot?.stack.append(view)
            host.target?.invalidate()
        }
        let routes = _NavigationRoutes()
        inner.env[_NavigationRoutesKey.self] = routes
        let add = addValue
        routes.append = { [weak slot, host = host.ref] key in
            slot?.stack.removeAll()
            if let add = add { add(key) } else { slot?.values.append(key) }
            host.target?.invalidate()
        }
        let path = readPath?() ?? slot.values
        let toolbarStart = host.toolbarEntries.count
        let title = host.navigationTitle
        var elements = _resolveView(root, inner.child(0))
        var depth = 0
        let remove = removeValue
        let goBack: () -> Void = { [weak slot, host = host.ref] in
            guard let slot = slot else { return }
            if !slot.stack.isEmpty { slot.stack.removeLast() }
            else if let remove = remove { remove() }
            else if !slot.values.isEmpty { slot.values.removeLast() }
            host.target?.invalidate()
        }
        inner.env._misc["dismiss"] = goBack   // R562: dismiss() on a page of the stack goes back to the page before it
        inner.env._misc["isPresented"] = true
        for key in path {
            guard let next = routes.destination(key) else { break }
            depth += 1
            host.toolbarEntries.removeSubrange(toolbarStart...)
            host.navigationTitle = title
            elements = _resolveView(next, inner.child(depth))
        }
        if let top = slot.stack.last {
            depth += slot.stack.count
            host.toolbarEntries.removeSubrange(toolbarStart...)
            host.navigationTitle = title
            elements = _resolveView(top, inner.child(depth))
        }
        // R562: a page that brings its own navigation button (Logic's "See All" pages) shows that one alone.
        let ownButton = host.toolbarEntries[min(toolbarStart, host.toolbarEntries.count)...].contains { $0.placement == ToolbarItemPlacement.navigation.raw }
        if depth > 0, !ownButton {
            _Node.markLeaks()
            host.toolbarEntries.append(_ToolbarEntry(placement: ToolbarItemPlacement.navigation.raw, env: ctx.env,
                view: AnyView(Button(action: goBack) { Image(systemName: "chevron.backward") })))
        }
        return elements
    }
}

public struct NavigationLink<Label: View, Destination: View>: View {
    internal var destination: Destination?
    internal var value: AnyHashable?
    internal var label: Label
    public init(destination: Destination, @ViewBuilder label: () -> Label) {
        self.destination = destination
        self.label = label()
    }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension NavigationLink: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        let push = ctx.env[_NavigationPushKey.self]
        let routes = ctx.env[_NavigationRoutesKey.self]
        let label = _single(_resolveView(self.label, ctx.child(0)))
        let enabled = ctx.env._isEnabled
        return [_ButtonElement(label, path: ctx.path, action: {
            guard enabled else { return }
            if let destination = self.destination { push?(AnyView(destination)) }
            else if let value = self.value, routes?.builders[ObjectIdentifier(type(of: value.base))] != nil {
                routes?.append?(value)
            }
        })]
    }
}

internal struct _NavigationTitleModifier: ViewModifier, _PrimitiveModifier {
    let title: Text
    typealias Body = Never
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        _Node.markLeaks()
        ctx.host.navigationTitle = title._string(ctx.env)
        return content(ctx)
    }
}

// MARK: - Toolbar content

public struct _ToolbarInputs { @usableFromInline init() {} }
public struct _ToolbarOutputs { @usableFromInline init() {} }
public struct _ToolbarItemList { @usableFromInline init() {} }

public protocol ToolbarContent {
    static func _makeToolbar(content: _GraphValue<Self>, inputs: _ToolbarInputs) -> _ToolbarOutputs
    static func _makeContent(content: _GraphValue<Self>, inputs: _GraphInputs, resolved: inout _ToolbarItemList)
    associatedtype Body: ToolbarContent
    @ToolbarContentBuilder var body: Body { get }
}
extension ToolbarContent {
    public static func _makeToolbar(content: _GraphValue<Self>, inputs: _ToolbarInputs) -> _ToolbarOutputs { _ToolbarOutputs() }
    public static func _makeContent(content: _GraphValue<Self>, inputs: _GraphInputs, resolved: inout _ToolbarItemList) {}
    public func sharedBackgroundVisibility(_ visibility: Visibility) -> some ToolbarContent {
        // Toolbar items here have no shared glass background to show or hide.
        self
    }
}

extension Never: ToolbarContent {}

/// One item for the window toolbar: where it goes and the SwiftUI view it shows.
internal struct _ToolbarEntry {
    var placement: Int
    var env: EnvironmentValues
    var view: AnyView
}

/// Toolbar content this module resolves itself.
internal protocol _PrimitiveToolbarContent {
    func _entries(_ ctx: _Context) -> [_ToolbarEntry]
}

internal func _toolbarEntries<C: ToolbarContent>(_ content: C, _ ctx: _Context) -> [_ToolbarEntry] {
    if let primitive = content as? _PrimitiveToolbarContent { return primitive._entries(ctx) }
    if C.Body.self == Never.self {
        _unsupported("toolbar content \(C.self)")
        return []
    }
    var copy = content
    _installDynamicProperties(&copy, ctx)
    return _toolbarEntries(copy.body, ctx.child(0))
}
internal func _toolbarEntriesAny(_ content: any ToolbarContent, _ ctx: _Context) -> [_ToolbarEntry] { _toolbarEntries(content, ctx) }

@resultBuilder
public struct ToolbarContentBuilder {
    @_alwaysEmitIntoClient public static func buildExpression<Content: ToolbarContent>(_ content: Content) -> Content { content }
    public static func buildBlock<Content: ToolbarContent>(_ content: Content) -> some ToolbarContent { content }
    public static func buildEither<TrueContent: ToolbarContent, FalseContent: ToolbarContent>(first: TrueContent) -> _ConditionalContent<TrueContent, FalseContent> {
        _ConditionalContent<TrueContent, FalseContent>(_toolbarStorage: .trueContent(first))
    }
    public static func buildEither<TrueContent: ToolbarContent, FalseContent: ToolbarContent>(second: FalseContent) -> _ConditionalContent<TrueContent, FalseContent> {
        _ConditionalContent<TrueContent, FalseContent>(_toolbarStorage: .falseContent(second))
    }
    public static func buildIf<Content: ToolbarContent>(_ content: Content?) -> Content? { content }
    @_alwaysEmitIntoClient public static func buildLimitedAvailability<Content: ToolbarContent>(_ content: Content) -> LimitedAvailabilityToolbarContent {
        LimitedAvailabilityToolbarContent(erasing: content)
    }
    @_alwaysEmitIntoClient public static func buildBlock<C0: ToolbarContent, C1: ToolbarContent>(_ c0: C0, _ c1: C1) -> TupleToolbarContent<(C0, C1)> {
        TupleToolbarContent((c0, c1))
    }
    @_alwaysEmitIntoClient public static func buildBlock<C0: ToolbarContent, C1: ToolbarContent, C2: ToolbarContent>(_ c0: C0, _ c1: C1, _ c2: C2) -> TupleToolbarContent<(C0, C1, C2)> {
        TupleToolbarContent((c0, c1, c2))
    }
    @_alwaysEmitIntoClient public static func buildBlock<C0: ToolbarContent, C1: ToolbarContent, C2: ToolbarContent, C3: ToolbarContent>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3) -> TupleToolbarContent<(C0, C1, C2, C3)> {
        TupleToolbarContent((c0, c1, c2, c3))
    }
}

public struct TupleToolbarContent<T>: ToolbarContent {
    internal var value: T
    public init(_ value: T) { self.value = value }
    public typealias Body = Never
    public var body: Never { return _primitiveBody(Self.self) }
}
extension TupleToolbarContent: _PrimitiveToolbarContent {
    func _entries(_ ctx: _Context) -> [_ToolbarEntry] {
        var out: [_ToolbarEntry] = []
        for (index, child) in Mirror(reflecting: value).children.enumerated() {
            if let content = child.value as? any ToolbarContent {
                out += _toolbarEntriesAny(content, ctx.child(index))
            } else {
                _unsupported("TupleToolbarContent element of type \(type(of: child.value))")
            }
        }
        return out
    }
}

extension _ConditionalContent: ToolbarContent where TrueContent: ToolbarContent, FalseContent: ToolbarContent {
    internal init(_toolbarStorage storage: Storage) { self.storage = storage }
    public var body: Never { return _primitiveBody(Self.self) }
}
extension _ConditionalContent: _PrimitiveToolbarContent where TrueContent: ToolbarContent, FalseContent: ToolbarContent {
    func _entries(_ ctx: _Context) -> [_ToolbarEntry] {
        switch storage {
        case .trueContent(let content): return _toolbarEntries(content, ctx.child(0))
        case .falseContent(let content): return _toolbarEntries(content, ctx.child(1))
        }
    }
}

extension Optional: ToolbarContent where Wrapped: ToolbarContent {
    public var body: Never { return _primitiveBody(Self.self) }
}
extension Optional: _PrimitiveToolbarContent where Wrapped: ToolbarContent {
    func _entries(_ ctx: _Context) -> [_ToolbarEntry] {
        switch self {
        case .some(let content): return _toolbarEntries(content, ctx.child(0))
        case .none: return []
        }
    }
}

extension Group: ToolbarContent where Content: ToolbarContent {
    public init(@ToolbarContentBuilder content: () -> Content) { self.content = content() }
    public var body: Never { return _primitiveBody(Self.self) }
}
extension Group: _PrimitiveToolbarContent where Content: ToolbarContent {
    func _entries(_ ctx: _Context) -> [_ToolbarEntry] { _toolbarEntries(content, ctx.child(0)) }
}

@usableFromInline
internal class _AnyToolbarContentBox {
    func entries(_ ctx: _Context) -> [_ToolbarEntry] { [] }
}
internal final class _ToolbarContentBox<C: ToolbarContent>: _AnyToolbarContentBox {
    let content: C
    init(_ content: C) { self.content = content }
    override func entries(_ ctx: _Context) -> [_ToolbarEntry] { _toolbarEntries(content, ctx) }
}

@frozen
public struct LimitedAvailabilityToolbarContent: ToolbarContent {
    @usableFromInline internal var storage: _AnyToolbarContentBox
    public init<Content: ToolbarContent>(erasing content: Content) { storage = _ToolbarContentBox(content) }
    public typealias Body = Never
    public var body: Never { return _primitiveBody(Self.self) }
}
extension LimitedAvailabilityToolbarContent: _PrimitiveToolbarContent {
    func _entries(_ ctx: _Context) -> [_ToolbarEntry] { storage.entries(ctx) }
}

public struct ToolbarItemPlacement {
    internal var raw: Int
    internal init(raw: Int) { self.raw = raw }
    public static var automatic: ToolbarItemPlacement { ToolbarItemPlacement(raw: 0) }
    public static var principal: ToolbarItemPlacement { ToolbarItemPlacement(raw: 1) }
    public static var navigation: ToolbarItemPlacement { ToolbarItemPlacement(raw: 2) }
    public static var primaryAction: ToolbarItemPlacement { ToolbarItemPlacement(raw: 3) }
    public static var status: ToolbarItemPlacement { ToolbarItemPlacement(raw: 4) }
    public static var confirmationAction: ToolbarItemPlacement { ToolbarItemPlacement(raw: 5) }
    public static var cancellationAction: ToolbarItemPlacement { ToolbarItemPlacement(raw: 6) }
    public static var destructiveAction: ToolbarItemPlacement { ToolbarItemPlacement(raw: 7) }
}

public struct ToolbarItem<ID, Content: View>: ToolbarContent {
    internal var placement: ToolbarItemPlacement
    internal var content: Content
    public typealias Body = Never
    public var body: Never { return _primitiveBody(Self.self) }
}
extension ToolbarItem where ID == () {
    public init(placement: ToolbarItemPlacement = .automatic, @ViewBuilder content: () -> Content) {
        self.placement = placement
        self.content = content()
    }
}
extension ToolbarItem: _PrimitiveToolbarContent {
    func _entries(_ ctx: _Context) -> [_ToolbarEntry] {
        [_ToolbarEntry(placement: placement.raw, env: ctx.env, view: AnyView(content))]
    }
}

internal struct _ToolbarModifier<C: ToolbarContent>: ViewModifier, _PrimitiveModifier {
    let content: C
    typealias Body = Never
    func _resolve(content inner: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        _Node.markLeaks()
        ctx.host.toolbarEntries += _toolbarEntries(content, ctx.child(-5100))
        return inner(ctx)
    }
}

extension View {
    public func toolbar<Content: ToolbarContent>(@ToolbarContentBuilder content: () -> Content) -> some View {
        modifier(_ToolbarModifier(content: content()))
    }
}

// MARK: - The window toolbar

/// Owns the NSToolbar that shows a hosting view's toolbar items in its window.
internal final class _ToolbarCoordinator: NSObject, NSToolbarDelegate {
    let toolbar: NSToolbar
    private var identifiers: [String] = []
    private var hosts: [String: NSHostingView<AnyView>] = [:]
    private var made: [String: NSToolbarItem] = [:]
    private static var serial = 0

    override init() {
        _ToolbarCoordinator.serial += 1
        toolbar = NSToolbar(identifier: "LogicBridgeSwiftUIToolbar\(_ToolbarCoordinator.serial)")
        super.init()
        toolbar.allowsUserCustomization = false
        toolbar.delegate = self
    }

    /// The item order of SwiftUI on macOS: navigation items lead, the principal item is centred, the rest trail.
    func update(_ entries: [_ToolbarEntry], window: NSWindow) {
        var leading: [(String, _ToolbarEntry)] = [], principal: [(String, _ToolbarEntry)] = [], trailing: [(String, _ToolbarEntry)] = []
        for (index, entry) in entries.enumerated() {
            let id = "lb.swiftui.item.\(entry.placement).\(index)"
            switch entry.placement {
            case ToolbarItemPlacement.navigation.raw, ToolbarItemPlacement.cancellationAction.raw: leading.append((id, entry))
            case ToolbarItemPlacement.principal.raw, ToolbarItemPlacement.status.raw: principal.append((id, entry))
            default: trailing.append((id, entry))
            }
        }
        let flexible = NSToolbarFlexibleSpaceItemIdentifier as String
        var ids = leading.map { $0.0 }
        ids.append(flexible)
        if !principal.isEmpty {
            ids += principal.map { $0.0 }
            ids.append(flexible)
        }
        ids += trailing.map { $0.0 }

        for (id, entry) in leading + principal + trailing {
            let host: NSHostingView<AnyView>
            if let existing = hosts[id] {
                host = existing
                host._host.baseEnvironment = entry.env
                host.rootView = entry.view
            } else {
                host = NSHostingView(rootView: entry.view)
                host._host.baseEnvironment = entry.env
                hosts[id] = host
            }
            let size = host.intrinsicContentSize
            let fitted = CGSize(width: ceil(max(size.width, 1)), height: ceil(max(size.height, 1)))
            if !_sameRect(host.frame, _rect(0, 0, fitted.width, fitted.height)) { host.frame = _rect(0, 0, fitted.width, fitted.height) }
            if let item = made[id] {
                item.minSize = fitted
                item.maxSize = fitted
            }
        }
        for id in hosts.keys where !ids.contains(id) { hosts[id] = nil; made[id] = nil }
        toolbar.centeredItemIdentifier = principal.count == 1 ? principal[0].0 : nil
        if ids != identifiers {
            identifiers = ids
            while !toolbar.items.isEmpty { toolbar.removeItem(at: toolbar.items.count - 1) }
            for (index, id) in ids.enumerated() { toolbar.insertItem(withItemIdentifier: id, at: index) }
        }
        if window.toolbar !== toolbar { window.toolbar = toolbar }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [String] { identifiers }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [String] { identifiers }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: String, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let host = hosts[itemIdentifier] else { return nil }
        let item = made[itemIdentifier] ?? NSToolbarItem(itemIdentifier: itemIdentifier)
        item.view = host
        item.minSize = host.frame.size
        item.maxSize = host.frame.size
        made[itemIdentifier] = item
        return item
    }
}

extension _Host {
    /// After a resolve: the window title and toolbar that the view tree asks for.
    func syncWindowChrome() {
        guard let view = view else { return }
        let window = view.window
        // R562: a sheet has no title bar; its toolbar items stand in a row at its bottom.
        if sheet != nil || (window?.sheetParent != nil && window?.contentView === view) { showSheetBar(in: view); return }
        guard let window = window else { return }
        if let title = navigationTitle, window.title != title { window.title = title }
        if toolbarEntries.isEmpty {
            if let coordinator = toolbar {
                if window.toolbar === coordinator.toolbar { window.toolbar = nil }
                toolbar = nil
            }
            return
        }
        if let existing = window.toolbar, existing !== toolbar?.toolbar {
            _unsupported("SwiftUI toolbar items in a window that already has an AppKit toolbar (the items are not shown)")
            return
        }
        let coordinator = toolbar ?? _ToolbarCoordinator()
        toolbar = coordinator
        coordinator.update(toolbarEntries, window: window)
    }
}
