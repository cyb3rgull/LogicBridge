// LogicBridge SwiftUI — Nodes.swift (R537)
// What makes a change cheap: the tree is not resolved again from its root for every change. Each view with a body of its
// own is a node that remembers its value, its environment and the elements it resolved to.
//   - A change names the path it concerns (a @State, an observed object, a timeline, a geometry reader). Only the node
//     that holds this path is resolved again, in place: its elements sit behind stable `_NodeElement`s in the tree.
//   - A node reached while its parent is resolved keeps its elements if the view's value and the environment are the
//     same as last time and nothing below it changed (SwiftUI's rule).
// A change without a path resolves everything, as before. LB_SWIFTUI_NODES=0 turns the nodes off,
// LB_SWIFTUI_VERIFY=1 resolves everything a second time after each partial pass and reports differences.
@_spi(Reflection) import Swift
import Foundation
import CoreGraphics
import AppKit
import Observation

// MARK: - The element in front of a node's elements

internal final class _NodeElement: _Element {
    var inner: _Element
    weak var node: _Node?
    init(_ inner: _Element, _ node: _Node) {
        self.inner = inner
        self.node = node
        super.init()
        restore()
    }
    /// What the element itself says; modifiers of the parent write over it.
    func restore() {
        traits = inner.traits
        layoutPriority = inner.layoutPriority
    }
    override var children: [_Element] { [inner] }
    override func sizeThatFits(_ proposal: _Proposal) -> CGSize { inner.sizeThatFits(proposal) }
    override func place(in rect: CGRect) {
        frame = rect
        inner.place(in: _rect(0, 0, rect.size.width, rect.size.height))
    }
    override var preferredSpacing: CGFloat? { inner.preferredSpacing }
    override func guide(_ key: AlignmentKey, in size: CGSize) -> CGFloat? { inner.guide(key, in: size) }
}

/// The element itself, without the nodes in front of it (for containers that ask what kind of element a child is).
internal func _core(_ element: _Element) -> _Element {
    var e = element
    while let node = e as? _NodeElement { e = node.inner }
    return e
}

// MARK: - Nodes

/// The node whose views are being resolved now (main thread only; nil outside a pass).
internal var _activeNode: _Node? {
    get { pthread_main_np() != 0 ? _resolvingNode : nil }
    set { _resolvingNode = newValue }
}
private var _resolvingNode: _Node?

/// What a view hands to a reader above it (preferences), and where in the order of the tree.
internal enum _Handed {
    case value(reader: _AnyPreferenceReader, Any)
    case nested(reader: _AnyPreferenceReader, _AnyPreferenceReader)
    case node(_Node)
}

internal class _Node {
    /// The environment values read here or below; only these make the node another one. / All of them count.
    var reads = Set<ObjectIdentifier>()
    var readsAll = false
    /// The parent's environment this node's one was made from.
    var above = EnvironmentValues()
    var handed: [_Handed] = []
    /// Something was handed up from here or below. / The node is being resolved.
    var hands = false, evaluating = false
    func read(_ below: _Node) {
        var node: _Node? = self
        while let n = node, (below.readsAll && !n.readsAll) || !below.reads.isSubset(of: n.reads) {
            n.reads.formUnion(below.reads)
            if below.readsAll { n.readsAll = true }
            if n.evaluating { return }
            node = n.parent
        }
    }
    func markHanding() {
        var node: _Node? = self
        while let n = node, !n.hands { n.hands = true; node = n.parent }
    }
    let path: _Path
    unowned let host: _Host
    var parent: _Node?
    var children: [_Node] = []
    var slotPaths: [_Path] = []
    var ctx: _Context
    var shown: [_NodeElement] = []
    /// The host's clock when this node or one below it was resolved last.
    var changedAt: UInt = 0
    /// Counts the times this node was resolved; `stamp` is the parent's count when it last took this node in.
    var round: UInt = 0
    var stamp: UInt = 0
    /// To be resolved again / a node below is to be resolved again / resolved again with everything below.
    var dirty = false, stale = false, deep = false
    /// The node hands something to the window (tool bar, title): resolved together with the root.
    var leaks = false
    /// The node shows the content of a modifier around it, which its value does not tell.
    var showsContent = false
    fileprivate var ticket: _ObservationTicket?

    init(_ path: _Path, _ ctx: _Context) { self.path = path; host = ctx.host; self.ctx = ctx }
    func produce() -> [_Element] { [] }

    static func markLeaks() {
        var node = _activeNode
        while let n = node, !n.leaks { n.leaks = true; node = n.parent }
    }
    /// Takes the resolved elements in; false if the parent has to see the new ones (another number, other traits).
    fileprivate func adopt(_ elements: [_Element]) -> Bool {
        guard elements.count == shown.count else { shown = elements.map { _NodeElement($0, self) }; return false }
        var same = true
        for (node, element) in zip(shown, elements) {
            if node.inner.layoutPriority != element.layoutPriority || !_Same.traits(node.inner.traits, element.traits) { same = false }
            node.inner = element
        }
        if !same { for node in shown { node.restore() } }
        return same
    }
}

internal final class _ViewNode<V: View>: _Node {
    var view: V
    init(_ view: V, _ ctx: _Context) { self.view = view; super.init(ctx.path, ctx) }
    override func produce() -> [_Element] { _resolveBody(view, ctx) }
}

/// A part of the tree with a content that is resolved again by itself (geometry reader, timeline, the root).
internal final class _BlockNode: _Node {
    var make: (_Context) -> [_Element]
    init(_ ctx: _Context, _ make: @escaping (_Context) -> [_Element]) { self.make = make; super.init(ctx.path, ctx) }
    override func produce() -> [_Element] { make(ctx) }
}

internal struct _Slot {
    var object: AnyObject
    var owner: ObjectIdentifier?
}

internal let _nodesOn = ProcessInfo.processInfo.environment["LB_SWIFTUI_NODES"] != "0"
internal let _verifyMore = ProcessInfo.processInfo.environment["LB_SWIFTUI_VERIFY"] == "2"
internal let _verifyNodes = ProcessInfo.processInfo.environment["LB_SWIFTUI_VERIFY"] != nil

extension _Host {
    // MARK: state

    func existing(_ path: _Path) -> AnyObject? { slots[path]?.object }
    /// The slot stays: the node being resolved uses it.
    func keep(_ path: _Path) {
        guard let node = _activeNode, node.host === self, 
              !borrowing || slots[path]?.owner == nil || slots[path]?.owner == ObjectIdentifier(node) else { return }
        slots[path]?.owner = ObjectIdentifier(node)
        node.slotPaths.append(path)
    }
    func slot<T: AnyObject>(_ path: _Path, _ make: () -> T) -> T {
        if let found = slots[path]?.object as? T { keep(path); return found }
        let made = make()
        slots[path] = _Slot(object: made, owner: nil)
        keep(path)
        return made
    }
    private func release(_ paths: [_Path], of node: _Node) {
        let id = ObjectIdentifier(node)
        for path in paths where slots[path]?.owner == id { slots[path] = nil }
    }

    // MARK: resolving

    func node<V: View>(_ view: V, _ ctx: _Context) -> [_Element] {
        guard let parent = _activeNode else { return _resolveBody(view, ctx) }
        if let found = nodes[ctx.path] {
            if found.parent === parent && found.stamp == parent.round && !found.dirty {
                // The same place asked for twice (a label measured and shown, say): an element has one place only.
                let before = borrowing; borrowing = true; defer { borrowing = before }
                return _resolveBody(view, ctx)
            }
            if let same = found as? _ViewNode<V> {
                if reuse, !same.dirty, !same.leaks, !same.showsContent, same.ctx.stackAxis == ctx.stackAxis,
                   _Same.value(same.view, view), same.ctx.env._same(as: ctx.env, same.readsAll ? nil : same.reads) {
                    // What it does not read may be another one: a view below that reads it later finds it (`current`).
                    same.ctx.env = ctx.env
                    same.above = parent.ctx.env
                    if same.stale { refresh(same) }
                    if !same.dirty {
                        attach(same, parent)
                        parent.read(same)
                        for element in same.shown { element.restore() }
                        reused += 1
                        return same.shown
                    }
                }
                if _traceReasons { reason(same, view, ctx) }
                same.view = view
                same.ctx = ctx
                attach(same, parent)
                _ = evaluate(same)
                for element in same.shown { element.restore() }
                return same.shown
            }
            destroy(found)
        }
        let made = _ViewNode(view, ctx)
        nodes[ctx.path] = made
        attach(made, parent)
        _ = evaluate(made)
        return made.shown
    }

    private func reason<V: View>(_ node: _ViewNode<V>, _ view: V, _ ctx: _Context) {
        guard passes > 12, passes % 40 == 0 else { return }
        let why = !reuse ? "all" : node.dirty ? "changed" : node.leaks ? "leaks" : node.showsContent ? "content" : node.ctx.stackAxis != ctx.stackAxis ? "axis"
            : !_Same.value(node.view, view) ? "value " + _Same.difference(node.view, view) : !node.ctx.env._same(as: ctx.env, node.readsAll ? nil : node.reads) ? "environment " + node.ctx.env._difference(ctx.env, node.reads) : "below"
        _stderr("LB_UI_WHY \(String(repeating: " ", count: ctx.path.ids.count))\(String("\(V.self)".prefix(60))): \(why.prefix(330))\n")
    }

    /// A block at this place, resolved now. Nil outside a pass: the caller resolves its content directly.
    func block(_ ctx: _Context, prepare: (_BlockNode) -> Void = { _ in }, make: @escaping (_Context) -> [_Element]) -> _BlockNode? {
        guard let parent = _activeNode, parent.host === self else { return nil }
        let node: _BlockNode
        if let found = nodes[ctx.path] as? _BlockNode, !(found.parent === parent && found.stamp == parent.round) {
            node = found
            node.make = make
            node.ctx = ctx
        } else {
            if let found = nodes[ctx.path] {
                if found.parent === parent && found.stamp == parent.round { return nil }
                destroy(found)
            }
            node = _BlockNode(ctx, make)
            nodes[ctx.path] = node
        }
        attach(node, parent)
        prepare(node)
        _ = evaluate(node)
        for element in node.shown { element.restore() }
        return node
    }

    private func attach(_ node: _Node, _ parent: _Node) {
        node.parent = parent
        node.stamp = parent.round
        parent.children.append(node)
        node.above = parent.ctx.env
        parent.handed.append(.node(node))
        if node.hands { parent.markHanding() }
    }

    /// Resolves a node again where it is.
    func evaluate(_ node: _Node) -> Bool {
        let before = node.children, slotsBefore = node.slotPaths
        node.children = []
        node.slotPaths = []
        node.round &+= 1
        let readsBefore = node.reads, readsAllBefore = node.readsAll
        node.reads.removeAll(keepingCapacity: true)
        node.readsAll = false
        node.dirty = false; node.stale = false; node.leaks = false; node.showsContent = false
        let handedBefore = node.handed
        node.handed = []
        node.hands = false
        node.evaluating = true
        let reuseBefore = reuse
        if node.deep { reuse = false; node.deep = false }
        let borrowingBefore = borrowing; borrowing = false; defer { borrowing = borrowingBefore } // (what is kept now is this node's)
        evaluated += 1
        let outer = _activeNode
        _activeNode = node
        let elements = _observed(node)
        _activeNode = outer
        node.evaluating = false
        reuse = reuseBefore
        tell(handedBefore, node.handed)
        // The nodes above answer for what is read below them.
        if let parent = node.parent, readsAllBefore != node.readsAll || readsBefore != node.reads || parent.evaluating { parent.read(node) }
        let same = node.adopt(elements)
        clock &+= 1
        var up: _Node? = node
        while let n = up { n.changedAt = clock; up = n.parent }
        for child in before where child.parent === node && child.stamp != node.round { destroy(child) }
        if !slotsBefore.isEmpty {
            if node.slotPaths.isEmpty { release(slotsBefore, of: node) }
            else if node.slotPaths != slotsBefore {
                let now = Set(node.slotPaths)
                release(slotsBefore.filter { !now.contains($0) }, of: node)
            }
        }
        return same
    }

    /// The readers whose share from one node is another one now.
    private func tell(_ before: [_Handed], _ now: [_Handed]) {
        var old: [(_AnyPreferenceReader, Any)] = [], new: [(_AnyPreferenceReader, Any)] = []
        for item in before { if case .value(let r, let x) = item { old.append((r, x)) } else if case .nested(let r, let inner) = item { old.append((r, inner)) } }
        for item in now { if case .value(let r, let x) = item { new.append((r, x)) } else if case .nested(let r, let inner) = item { new.append((r, inner)) } }
        if old.isEmpty && new.isEmpty { return }
        if old.count == new.count && zip(old, new).allSatisfy({ $0.0 === $1.0 && _Same.anyValue($0.1, $1.1) }) { return }
        for (reader, _) in old + new { reader.changed() }
    }
    /// A view resolved something from what the views below it handed over, and that has changed.
    func again(_ node: _Node?, _ path: _Path) {
        if refreshing > 0, let node = node, nodes[node.path] === node || node === rootNode { node.dirty = true } else { invalidate(path) }
    }

    /// The nodes above may have been kept with another environment than this one was made from (in values nobody below
    /// them read). A node resolved by itself takes them over, except where something in between sets them.
    func bringEnvironment(_ node: _Node) {
        guard let parent = node.parent else { return }
        bringEnvironment(parent)
        node.ctx.env._bring(from: parent.ctx.env, before: node.above)
        node.above = parent.ctx.env
    }

    /// Brings the nodes below a node up to date. The node itself becomes dirty if it has to see a change.
    private func refresh(_ node: _Node) {
        node.stale = false
        refreshing += 1
        defer { refreshing -= 1 }
        for child in node.children {
            if node.dirty { return }
            if child.stale && !child.dirty { refresh(child) }
            guard child.dirty else { continue }
            if child.leaks {
                if _traceReasons, passes % 40 == 0 { _stderr("LB_UI_WHY hands up \(String("\(type(of: child))".prefix(90)))\n") }
                node.dirty = true; return
            }
            bringEnvironment(child)
            let same = evaluate(child)
            if _traceReasons, passes % 40 == 0 { _stderr("LB_UI_WHY in place \(String("\(type(of: child))".prefix(90))) same=\(same) leaks=\(child.leaks)\n") }
            if !same || child.leaks { node.dirty = true; return }
        }
    }

    private func destroy(_ node: _Node) {
        node.ticket?.retire()
        node.ticket = nil
        for child in node.children where child.parent === node { destroy(child) }
        node.children = []
        let handed = node.handed
        node.handed = []
        if node.hands { tell(handed, []) }
        node.parent = nil
        release(node.slotPaths, of: node)
        if nodes[node.path] === node { nodes[node.path] = nil }
    }

    private func mark(_ path: _Path, deep: Bool, _ root: _Node) {
        var p = path
        while true {
            if let node = nodes[p] {
                node.dirty = true
                if deep { node.deep = true }
                var above = node.parent
                while let a = above, !a.stale { a.stale = true; above = a.parent }
                return
            }
            if p.ids.isEmpty { root.dirty = true; if deep { root.deep = true }; return }
            p = p.dropLast()
        }
    }

    /// One pass: everything that changed since the last one. `make` resolves the root view.
    func update(_ make: @escaping (_Context) -> [_Element]) {
        let all = needsResolve || root == nil || !_nodesOn
        let paths = dirtyPaths
        wholePass = all
        dirtyPaths.removeAll(keepingCapacity: true)
        needsResolve = false
        passes &+= 1
        evaluated = 0
        reused = 0
        let ctx = _Context(env: baseEnvironment, path: _Path(), host: self)
        let top: _BlockNode
        if let node = rootNode { top = node; node.make = make; node.ctx = ctx }
        else { top = _BlockNode(ctx, make); rootNode = top; top.dirty = true }
        if all || rootChanged {
            if all { for (path, slot) in slots where slot.owner == nil { slots[path] = nil } }
            for (path, deep) in paths { mark(path, deep: deep, top) }
            top.dirty = true
            if all { top.deep = true }
        } else {
            for (path, deep) in paths { mark(path, deep: deep, top) }
            if top.stale && !top.dirty { refresh(top) }
        }
        rootChanged = false
        reuse = true
        if top.dirty {
            // Tool bar entries and the title come from anywhere below; the nodes that give them are resolved with the root.
            toolbarEntries = []
            navigationTitle = nil
            _ = evaluate(top)
            root = _single(top.shown)
        }
        if _traceNodes { _stderr("LB_UI_NODES \(ObjectIdentifier(self)) all=\(all) paths=\(paths.count) evaluated=\(evaluated) kept=\(reused) nodes=\(nodes.count) slots=\(slots.count)\n") }
    }

    /// The view is gone: everything it held goes with it (the nodes refer to the host and the host to them).
    func tearDown() {
        if let top = rootNode { destroy(top) }
        rootNode = nil
        root = nil
        nodes.removeAll()
        slots.removeAll()
        platformViews.removeAll()
        afterPlacement.removeAll()
    }

    // MARK: changes

    /// Something the views at this path read has changed. The change may be announced before it is made, so a pass that
    /// comes in between (a synchronous layout) does not count: the path stays noted for the pass after this turn.
    func invalidate(_ path: _Path, deep: Bool = false) {
        traceWork("invalidate path \(path.ids.count) pending=\(scheduled)")
        dirtyPaths[path] = deep || dirtyPaths[path] == true
        laterPaths[path] = deep || laterPaths[path] == true
        schedule()
    }
}
private let _traceNodes = ProcessInfo.processInfo.environment["LB_TRACE_SWIFTUI_NODES"] != nil

private let _traceReasons = ProcessInfo.processInfo.environment["LB_TRACE_SWIFTUI_NODES"] == "2"

extension _Same {
    static func difference<T>(_ a: T, _ b: T, _ depth: Int = 0) -> String {
        var out: [String] = []
        withUnsafePointer(to: a) { pa in withUnsafePointer(to: b) { pb in
            guard unsafeBitCast(T.self as Any.Type, to: UnsafePointer<UInt>.self).pointee == 0x200 else { return }
            _ = _forEachField(of: T.self, options: []) { name, offset, type, _ in
                let x = UnsafeRawPointer(pa) + offset, y = UnsafeRawPointer(pb) + offset
                if !any(type, x, y, 1) {
                    func open<F>(_ type: F.Type) -> String {
                        let deeper = depth < 5 ? difference(x.assumingMemoryBound(to: F.self).pointee, y.assumingMemoryBound(to: F.self).pointee, depth + 1) : ""
                        return deeper.isEmpty ? ":" + "\(type)".prefix(50) : "." + deeper
                    }
                    out.append(String(cString: name) + _openExistential(type, do: open))
                }
                return true
            }
        } }
        return out.prefix(3).joined(separator: " ")
    }
    static func anyDifference(_ a: Any, _ b: Any) -> String {
        guard type(of: a) == type(of: b) else { return "type" }
        func open<T>(_ x: T) -> String { (b as? T).map { difference(x, $0) } ?? "?" }
        return "\(type(of: a))".prefix(40) + "{" + _openExistential(a, do: open) + "}"
    }
}
extension EnvironmentValues {
    func _difference(_ o: EnvironmentValues, _ keys: Set<ObjectIdentifier>) -> String {
        var out: [String] = []
        if _font != o._font { out.append("font") }
        if _foregroundColor != o._foregroundColor { out.append("foreground") }
        if _accentColor != o._accentColor { out.append("accent") }
        if !_Same.value(_buttonStyle, o._buttonStyle) { out.append("buttonStyle") }
        if !_Same.value(_toggleStyle, o._toggleStyle) { out.append("toggleStyle") }
        if !_Same.value(_labelStyle, o._labelStyle) { out.append("labelStyle") }
        for (key, x) in _values where keys.contains(key) { if let y = o._values[key] { if !_Same.anyValue(x, y) { out.append(_Same.anyDifference(x, y)) } } else { out.append("-" + "\(type(of: x))".prefix(60)) } }
        for (key, x) in _misc { if let y = o._misc[key], _Same.anyValue(x, y) { continue }; out.append(key) }
        for (key, x) in _objects where o._objects[key] !== x { out.append("\(type(of: x))") }
        return out.joined(separator: " ")
    }
}

// MARK: - @Observable models

// Each node is told by itself when a property it read changes. The Observation library hands the reads of an inner
// tracking scope to the scope around it, which would make every node above change as well: the current scope, a
// thread-specific value of that library, is put aside while a node is resolved.
@_silgen_name("pthread_getspecific") private func _threadValue(_ key: UInt) -> UnsafeMutableRawPointer?
@_silgen_name("pthread_setspecific") private func _setThreadValue(_ key: UInt, _ value: UnsafeMutableRawPointer?) -> Int32
private let _scopeKey: UInt? = {
    var before: [UnsafeMutableRawPointer?] = [], found: [UInt] = []
    for key in 0..<UInt(512) { before.append(_threadValue(key)) }
    withObservationTracking {
        for key in 0..<UInt(512) where _threadValue(key) != before[Int(key)] { found.append(key) }
    } onChange: {}
    if found.count != 1 { _stderr("SwiftUI (LogicBridge): observation scope not found (\(found.count)); every model change resolves whole views\n") }
    return found.count == 1 ? found[0] : nil
}()

/// Lets a tracking scope end before one of its properties changes (the library only ends it by a change).
fileprivate final class _ObservationTicket: Observable {
    private let registrar = ObservationRegistrar()
    private var key: Bool { false }
    private(set) var active = true
    func register() { registrar.access(self, keyPath: \.key) }
    func retire() {
        guard active else { return }
        active = false
        registrar.withMutation(of: self, keyPath: \.key) {}
    }
}

extension _Host {
    fileprivate func _observed(_ node: _Node) -> [_Element] {
        node.ticket?.retire()
        node.ticket = nil
        guard let key = _scopeKey else {
            if node.parent != nil { return node.produce() }
            return withObservationTracking { node.produce() } onChange: { [ref] in
                DispatchQueue.main.async { ref.target?.invalidate() }
            }
        }
        let outer = _threadValue(key)
        _ = _setThreadValue(key, nil)
        defer { _ = _setThreadValue(key, outer) }
        let ticket = _ObservationTicket()
        let path = node.path, top = node.parent == nil
        return withObservationTracking {
            let elements = node.produce()
            // Nothing read (the scope's list is empty): nothing to end later.
            if let list = _threadValue(key), list.load(as: UInt.self) != 0 { ticket.register(); node.ticket = ticket }
            return elements
        } onChange: { [ref, weak ticket] in
            guard let ticket = ticket, ticket.active else { return }
            DispatchQueue.main.async { if top { ref.target?.invalidate() } else { ref.target?.invalidate(path) } }
        }
    }
}

// MARK: - Sameness

/// Property wrappers whose own value only matters when a view appears (the state lives in the host).
internal protocol _InitialOnly {}
extension State: _InitialOnly {}
extension LazyState: _InitialOnly {}
extension StateObject: _InitialOnly {}
/// Types that know more about sameness than their bits tell.
internal protocol _Comparable { static func _same(_ a: UnsafeRawPointer, _ b: UnsafeRawPointer) -> Bool }

/// Whether two view values are the same, as SwiftUI decides it: the same bits, or field by field the same or equal.
/// Closures with a context are never the same.
internal enum _Same {
    private struct Field { let offset: Int; let type: Any.Type }
    private struct Plan { let fields: [Field]; let equatable: Bool }
    private static var plans: [ObjectIdentifier: Plan] = [:]
    private static func plan<T>(_ type: T.Type) -> Plan {
        let id = ObjectIdentifier(type)
        if let known = plans[id] { return known }
        var fields: [Field] = []
        // Structures only (metadata kind 0x200): the mirror of an existential type needs a value.
        if unsafeBitCast(type as Any.Type, to: UnsafePointer<UInt>.self).pointee == 0x200 {
            _ = _forEachField(of: type, options: []) { _, offset, fieldType, _ in fields.append(Field(offset: offset, type: fieldType)); return true }
        }
        let made = Plan(fields: fields, equatable: isEquatable(type))
        plans[id] = made
        return made
    }
    static func value<T>(_ a: T, _ b: T) -> Bool {
        withUnsafePointer(to: a) { pa in withUnsafePointer(to: b) { pb in typed(T.self, UnsafeRawPointer(pa), UnsafeRawPointer(pb), 0) } }
    }
    fileprivate static func any(_ type: Any.Type, _ a: UnsafeRawPointer, _ b: UnsafeRawPointer, _ depth: Int) -> Bool {
        func open<T>(_ type: T.Type) -> Bool { typed(type, a, b, depth) }
        return _openExistential(type, do: open)
    }
    /// Two objects of one class without any storage.
    private static func stateless(_ a: UnsafeRawPointer, _ b: UnsafeRawPointer) -> Bool {
        let p = a.load(as: UInt.self), q = b.load(as: UInt.self)
        guard p != 0, q != 0, (p | q) & (1 << 63 | 7) == 0, let x = UnsafeRawPointer(bitPattern: p), let y = UnsafeRawPointer(bitPattern: q),
              x.load(as: UInt.self) == y.load(as: UInt.self) else { return false }
        // The class it is, not the one the field names; an Objective-C object keeps things elsewhere (class clusters).
        let object = Unmanaged<AnyObject>.fromOpaque(x).takeUnretainedValue()
        return !(object is NSObject) && class_getInstanceSize(type(of: object)) <= 16
    }
    /// Kept apart from the generic code: this compiler cannot specialise the cast to an existential metatype.
    @inline(never) private static func equal(_ type: Any.Type, _ a: UnsafeRawPointer, _ b: UnsafeRawPointer) -> Bool {
        func open<E: Equatable>(_ type: E.Type) -> Bool { a.assumingMemoryBound(to: E.self).pointee == b.assumingMemoryBound(to: E.self).pointee }
        guard let equatable = type as? any Equatable.Type else { return false }
        return open(equatable)
    }
    @inline(never) private static func isEquatable(_ type: Any.Type) -> Bool { type is any Equatable.Type }
    @_semantics("optimize.sil.specialize.generic.never")
    private static func typed<T>(_ type: T.Type, _ a: UnsafeRawPointer, _ b: UnsafeRawPointer, _ depth: Int) -> Bool {
        let size = MemoryLayout<T>.size
        if size == 0 || memcmp(a, b, size) == 0 { return true }
        if type is _InitialOnly.Type { return true }
        if T.self is AnyClass { return stateless(a, b) }
        if let own = type as? _Comparable.Type { return own._same(a, b) }
        let plan = self.plan(type)
        if plan.equatable { return equal(type, a, b) }
        guard depth < 10, !plan.fields.isEmpty else { return false }
        for field in plan.fields where !any(field.type, a + field.offset, b + field.offset, depth + 1) { return false }
        return true
    }
    static func anyValue(_ a: Any, _ b: Any) -> Bool {
        guard type(of: a) == type(of: b) else { return false }
        func open<T>(_ x: T) -> Bool { (b as? T).map { value(x, $0) } ?? false }
        return _openExistential(a, do: open)
    }
    static func traits(_ a: [ObjectIdentifier: Any], _ b: [ObjectIdentifier: Any]) -> Bool {
        if a.isEmpty && b.isEmpty { return true }
        // What accessibility modifiers wrote does not matter to the views above.
        if a[_accessibilityTraitID] != nil || b[_accessibilityTraitID] != nil {
            var x = a, y = b
            x[_accessibilityTraitID] = nil; y[_accessibilityTraitID] = nil
            return traits(x, y)
        }
        return table(a, b)
    }
    static func table<K: Hashable>(_ a: [K: Any], _ b: [K: Any]) -> Bool {
        if unsafeBitCast(a, to: UInt.self) == unsafeBitCast(b, to: UInt.self) { return true }
        guard a.count == b.count else { return false }
        for (key, x) in a {
            guard let y = b[key], anyValue(x, y) else { return false }
        }
        return true
    }
}

extension AnyView: _Comparable {
    static func _same(_ a: UnsafeRawPointer, _ b: UnsafeRawPointer) -> Bool {
        let x = a.assumingMemoryBound(to: AnyView.self).pointee.storage, y = b.assumingMemoryBound(to: AnyView.self).pointee.storage
        return x === y || x.isSame(as: y)
    }
}
extension Array: _Comparable {
    static func _same(_ a: UnsafeRawPointer, _ b: UnsafeRawPointer) -> Bool {
        let x = a.assumingMemoryBound(to: Self.self).pointee, y = b.assumingMemoryBound(to: Self.self).pointee
        guard x.count == y.count, x.count <= 4096 else { return false }
        return x.withUnsafeBufferPointer { p in y.withUnsafeBufferPointer { q in
            for i in 0..<p.count where !_Same.value(p[i], q[i]) { return false }
            return true
        } }
    }
}
extension Optional: _Comparable {
    static func _same(_ a: UnsafeRawPointer, _ b: UnsafeRawPointer) -> Bool {
        switch (a.assumingMemoryBound(to: Self.self).pointee, b.assumingMemoryBound(to: Self.self).pointee) {
        case (nil, nil): return true
        case (let x?, let y?): return _Same.value(x, y)
        default: return false
        }
    }
}
extension Transaction: _Comparable {
    static func _same(_ a: UnsafeRawPointer, _ b: UnsafeRawPointer) -> Bool {
        a.assumingMemoryBound(to: Transaction.self).pointee._same(as: b.assumingMemoryBound(to: Transaction.self).pointee)
    }
}
extension Binding: _Comparable {
    static func _same(_ a: UnsafeRawPointer, _ b: UnsafeRawPointer) -> Bool {
        let x = a.assumingMemoryBound(to: Self.self).pointee, y = b.assumingMemoryBound(to: Self.self).pointee
        return x.location.isSame(as: y.location) && _Same.value(x._value, y._value) && _Same.value(x.transaction, y.transaction)
    }
}

extension EnvironmentValues {
    /// Whether views see the same in both. Unknown differences count as differences.
    internal func _same(as o: EnvironmentValues, _ keys: Set<ObjectIdentifier>? = nil) -> Bool {
        if s === o.s { return true }
        return _multilineTextAlignment == o._multilineTextAlignment && _controlSize == o._controlSize && _isEnabled == o._isEnabled
            && _lineLimit == o._lineLimit && _colorScheme == o._colorScheme && _font == o._font
            && _foregroundColor == o._foregroundColor && _accentColor == o._accentColor
            && _Same.value(_buttonStyle, o._buttonStyle) && _Same.value(_toggleStyle, o._toggleStyle)
            && _Same.value(_labelStyle, o._labelStyle) && _Same.value(_labeledContentStyle, o._labeledContentStyle)
            && _Same.value(_disclosureGroupStyle, o._disclosureGroupStyle)
            && _Same.table(_misc, o._misc) && (keys.map { _valuesSame(o, $0) } ?? (_Same.table(_values, o._values) && _objectsSame(o)))
    }
    private func _valuesSame(_ o: EnvironmentValues, _ keys: Set<ObjectIdentifier>) -> Bool {
        if unsafeBitCast(_values, to: UInt.self) == unsafeBitCast(o._values, to: UInt.self) && unsafeBitCast(_objects, to: UInt.self) == unsafeBitCast(o._objects, to: UInt.self) { return true }
        for key in keys {
            if let x = _values[key] { guard let y = o._values[key], _Same.anyValue(x, y) else { return false } }
            else if o._values[key] != nil { return false }
            if _objects[key] !== o._objects[key] { return false }
        }
        return true
    }
    /// Takes over what became another value above: `before` is what this environment was made from, `now` what it would be made from now.
    internal mutating func _bring(from now: EnvironmentValues, before: EnvironmentValues) {
        if unsafeBitCast(now._values, to: UInt.self) != unsafeBitCast(before._values, to: UInt.self) {
            for (key, x) in now._values {
                if let was = before._values[key], _Same.anyValue(was, x) { continue }
                if let own = _values[key] { if let was = before._values[key], _Same.anyValue(own, was) { _values[key] = x } }
                else if before._values[key] == nil { _values[key] = x }
            }
        }
        if unsafeBitCast(now._objects, to: UInt.self) != unsafeBitCast(before._objects, to: UInt.self) {
            for (key, x) in now._objects where before._objects[key] !== x && _objects[key] === before._objects[key] { _objects[key] = x }
        }
    }
    private func _objectsSame(_ o: EnvironmentValues) -> Bool {
        guard _objects.count == o._objects.count else { return false }
        for (key, object) in _objects where o._objects[key] !== object { return false }
        return true
    }
}

// MARK: - Verification

extension _Host {
    /// One line per element: kind, place and what it draws.
    func picture() -> [String] {
        var lines: [String] = []
        func f(_ v: CGFloat) -> String { "\((v * 8).rounded() / 8)" }
        func visit(_ e: _Element, _ depth: Int) {
            var line = String(repeating: " ", count: depth) + "\(type(of: e))".prefix(80) + " \(f(e.frame.origin.x)),\(f(e.frame.origin.y)) \(f(e.frame.size.width))x\(f(e.frame.size.height))"
            if let text = e as? _TextElement, text.string.length > 0 { line += " \(text.string.string.count) signs \(text.string.string.hashValue) \(String(describing: text.string.attribute(NSAttributedString.Key(rawValue: NSForegroundColorAttributeName), at: 0, effectiveRange: nil)))" }
            if _verifyMore, let node = (e as? _NodeElement)?.node { line += " \("\(type(of: node))".prefix(300)) dirty=\(node.dirty) leaks=\(node.leaks) reads=\(node.reads.count)\(node.readsAll ? "+all" : "")" }
            lines.append(line)
            for child in e.children { visit(child, depth + 1) }
        }
        if let root = root { visit(root, 0) }
        return lines
    }
    func verify(_ name: String, _ all: () -> Void) {
        let before = picture(), waiting = needsResolve || !dirtyPaths.isEmpty // (state set by this pass itself, a measured size say)
        all()
        let after = picture()
        verified += 1
        if before != after {
            let i = zip(before, after).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? min(before.count, after.count)
            _stderr("LB_UI_VERIFY \(name.prefix(60)) differs in line \(i) of \(before.count)/\(after.count)\(waiting ? " (the next pass waits)" : ""):\n  kept  \(i < before.count ? before[i] : "-")\n  whole \(i < after.count ? after[i] : "-")\n")
            if _verifyMore {
                for (tag, lines) in [("kept", before), ("whole", after)] {
                    var above: [String] = [], depth = i < lines.count ? lines[i].prefix { $0 == " " }.count : 0
                    for line in lines[..<min(i, lines.count)].reversed() { let d = line.prefix { $0 == " " }.count; if d < depth { above.insert(line, at: 0); depth = d } }
                    _stderr("LB_UI_TREE \(tag)\n" + (above + lines[min(i, lines.count)..<min(lines.count, i + 25)]).joined(separator: "\n") + "\nLB_UI_TREE end\n")
                }
            }
        } else if verified % 25 == 0 { _stderr("LB_UI_VERIFY \(name.prefix(60)) \(verified) passes compared\n") }
    }
}
