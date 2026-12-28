// LogicBridge SwiftUI — Engine.swift
// How a view value becomes pixels. One pass, repeated whenever state changes:
//   1. resolve: walk the view value (asking custom views for `body`) and build a tree of `_Element`s,
//   2. layout:  ask elements for sizes (SwiftUI's propose/answer protocol) and place them,
//   3. draw:    elements draw themselves with AppKit drawing calls into the hosting NSView.
// State lives in the host, keyed by the position of the view in the tree (`_Path`), so it survives the rebuild.
@_spi(Reflection) import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import AppKit
import Combine

// MARK: - Small geometry helpers (the CoreGraphics Swift overlay does not exist here)

@inline(__always) internal func _rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
    CGRect(origin: CGPoint(x: x, y: y), size: CGSize(width: w, height: h))
}
internal extension CGRect {
    var _maxX: CGFloat { origin.x + size.width }
    var _maxY: CGFloat { origin.y + size.height }
    func _contains(_ p: CGPoint) -> Bool { p.x >= origin.x && p.y >= origin.y && p.x < _maxX && p.y < _maxY }
}
internal func _sameRect(_ a: CGRect, _ b: CGRect) -> Bool {
    a.origin.x == b.origin.x && a.origin.y == b.origin.y && a.size.width == b.size.width && a.size.height == b.size.height
}
internal let _zeroSize = CGSize(width: 0, height: 0)
internal let _zeroPoint = CGPoint(x: 0, y: 0)

// MARK: - Diagnostics

internal func _stderr(_ text: String) {
    text.withCString { _ = write(2, $0, strlen($0)) }
}

private var _reported = Set<String>()
/// Reports once per message that something SwiftUI would do is not implemented here; nothing is drawn for it.
internal func _unsupported(_ what: String) {
    if _reported.insert(what).inserted {
        _stderr("SwiftUI (LogicBridge): not implemented: " + what + "\n")
    }
}
internal let _dumpFilter = ProcessInfo.processInfo.environment["LB_TRACE_SWIFTUI_DUMP"]
internal let _traceClicks = ProcessInfo.processInfo.environment["LB_TRACE_SWIFTUI_CLICK"] != nil
internal let _dumpBody = ProcessInfo.processInfo.environment["LB_TRACE_SWIFTUI_DUMP_BODY"] != nil
internal let _dumpDepth = Int(ProcessInfo.processInfo.environment["LB_TRACE_SWIFTUI_DUMP_DEPTH"] ?? "") ?? 4
internal let _traceEnabled = ProcessInfo.processInfo.environment["LB_TRACE_SWIFTUI"] != nil
internal func _trace(_ message: @autoclosure () -> String) {
    if _traceEnabled { _stderr("LB_SWIFTUI " + message() + "\n") }
}

// MARK: - Appearance

/// Light or dark, as AppKit draws now: the appearance of the view being drawn (NSAppearance.currentDrawing),
/// which follows the window's appearance and Logic's own dark appearance.
internal enum _Appearance {
    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [NSAppearanceNameAqua, NSAppearanceNameDarkAqua]) == NSAppearanceNameDarkAqua
    }
    static var isDarkNow: Bool { isDark(NSAppearance.currentDrawing) }
}

// MARK: - Identity

internal struct _Path: Hashable {
    private(set) var ids: [Int] = []
    /// Kept while the path grows: paths are looked up all the time.
    private var mixed: UInt = 0x9E3779B97F4A7C15
    private mutating func add(_ id: Int) {
        ids.append(id)
        mixed = (mixed ^ UInt(bitPattern: id)) &* 0xFF51AFD7ED558CCD
        mixed ^= mixed >> 32
    }
    func appending(_ id: Int) -> _Path { var p = self; p.add(id); return p }
    func dropLast() -> _Path { var p = _Path(); for id in ids.dropLast() { p.add(id) }; return p }
    /// Whether the other path is this one or below it.
    func contains(_ other: _Path) -> Bool { other.ids.count >= ids.count && other.ids.starts(with: ids) }
    static func == (a: _Path, b: _Path) -> Bool { a.mixed == b.mixed && a.ids == b.ids }
    func hash(into hasher: inout Hasher) { hasher.combine(mixed) }
}

// MARK: - Host state (one per hosting view)

private let _traceWork = ProcessInfo.processInfo.environment["LB_TRACE_SWIFTUI_WORK"] != nil

// QPC nanoseconds in this Win32 host, same origin as LB_INPUT and LB_PRESENT.
// Wait denotes a queue span, never a CPU interval.
@_silgen_name("mach_absolute_time") private func _phaseClock() -> UInt64
private let _phaseDetail = ProcessInfo.processInfo.environment["LB_TRACE_SWIFTUI_PHASE"] != nil
private let _phaseEnabled = _phaseDetail || ProcessInfo.processInfo.environment["LB_MANUAL_TRACE"] != nil
private final class _PhaseBucket {
    var counts: [String:Int] = [:]
    var nanos: [String:UInt64] = [:]
    var maxWait: UInt64 = 0
    var first: UInt64 = 0
    func record(_ kind: String, _ a: UInt64, _ b: UInt64, _ host: _Host) {
        guard b >= a else { return }
        if first == 0 { first = a }
        if kind == "wait" { maxWait = max(maxWait,b-a) }
        counts[kind,default:0] += 1
        nanos[kind,default:0] += b-a
        guard kind == "draw" else { return }
        let fields = nanos.keys.sorted().map { "\($0)=\(counts[$0] ?? 0)/\(nanos[$0] ?? 0)" }.joined(separator:" ")
        _stderr("LB_UI_DRAW id=\(UInt(bitPattern:ObjectIdentifier(host))) first=\(first) a=\(a) b=\(b) maxWait=\(maxWait) \(fields)\n")
        first = 0
        maxWait = 0
        counts.removeAll(keepingCapacity:true)
        nanos.removeAll(keepingCapacity:true)
    }
}

extension _Host {
    @inline(__always) internal func phaseBegin() -> UInt64 {
        _phaseEnabled ? _phaseClock() : 0
    }
    @inline(__always) internal func phaseEnd(_ kind: String, _ start: UInt64) {
        guard start != 0 else { return }
        let end = _phaseClock()
        bucket?.record(kind,start,end,self)
        guard _phaseDetail else { return }
        _stderr("LB_UI_PHASE id=\(UInt(bitPattern:ObjectIdentifier(self))) k=\(kind) a=\(start) b=\(end)\n")
    }
}

/// Leads to a host while it lives, without a weak reference to it: those make every retain and release of the object
/// several times as expensive, and contexts are copied all the time.
internal final class _HostRef {
    fileprivate(set) unowned(unsafe) var target: _Host?   // main thread only
    /// What the views at a path (nil: all of them) read has changed. May come from any thread: a program sets state in the background
    /// against the rules, and the host and its tables belong to the main thread.
    func changed(_ path: _Path?) {
        guard pthread_main_np() != 0 else { DispatchQueue.main.async { self.changed(path) }; return }
        if let path = path { target?.invalidate(path) } else { target?.invalidate() }
    }
}
@propertyWrapper internal struct _HostLink {
    private(set) var ref: _HostRef?
    var projectedValue: _HostRef? { ref }
    init() {}
    init(wrappedValue: _Host?) { ref = wrappedValue?.ref }
    var wrappedValue: _Host? { get { ref?.target } set { ref = newValue?.ref } }
}

internal final class _Host {
    let ref = _HostRef()
    init() { ref.target = self }
    deinit { ref.target = nil }
    private let bucket: _PhaseBucket? = _phaseEnabled ? _PhaseBucket() : nil
    // Stamp the origin without logging any model values or user content.
    func traceWork(_ message: @autoclosure () -> String) {
        if _traceWork {
            _stderr("LB_UI_WORK \(ObjectIdentifier(self)) \(message())\n")
        }
    }
    weak var view: NSView?
    /// Persistent per-view storage: state boxes, subscriptions.
    var slots: [_Path: _Slot] = [:]
    /// The resolved tree (Nodes.swift) and what changed in it since the last pass.
    var nodes: [_Path: _Node] = [:]
    var rootNode: _BlockNode?
    var rootChanged = false
    var dirtyPaths: [_Path: Bool] = [:]
    var laterPaths: [_Path: Bool] = [:]
    private var laterAll: UInt?
    var passes: UInt = 0
    var reuse = true
    /// The place being resolved belongs to a node already: what is kept there stays that node's.
    var borrowing = false
    var evaluated = 0, reused = 0, refreshing = 0
    /// Goes on with each node resolved; the picture drawn last (Damage.swift).
    var clock: UInt = 0
    var drawn: _Drawn?
    var redrawAll = false
    var verified = 0
    var verifiedPass: UInt = 0
    /// The last pass resolved everything.
    var wholePass = true
    var measurementPass: UInt = 0
    // Identical font requests in one body pass share one resolved face.
    // Drop the table at the end so a registry change reaches the next pass.
    var resolvingFonts: [Font: NSFont] = [:]
    fileprivate var propertyFields: [ObjectIdentifier: [_FieldInfo]] = [:]
    var symbolPaints: [String: _SymbolPaint] = [:]
    func textFont(_ font: Font, _ env: EnvironmentValues) -> NSFont {
        guard resolving else { return font.provider.resolve(env) }
        if let result = resolvingFonts[font] { return result }
        let result = font.provider.resolve(env)
        if resolvingFonts.count < 64 { resolvingFonts[font] = result }
        return result
    }
    var afterPlacement: [() -> Void] = []
    var pressed: _Path?
    var hovered: _Path?
    var root: _Element?
    var needsResolve = true
    /// AppKit views owned by elements, by identity, and the ones seen in the current layout pass.
    var platformViews: [ObjectIdentifier: NSView] = [:]
    var platformSeen = Set<ObjectIdentifier>()
    /// The element path that has keyboard focus, and the focus bindings that follow it.
    var focusedPath: _Path?
    var scheduled = false
    var resolving = false
    var baseEnvironment = EnvironmentValues()
    /// R562: the sheet this view is the content of.
    weak var sheet: _SheetSlot?
    /// R575: the popover this view is the content of.
    weak var popover: _PopoverSlot?
    /// Window chrome the view tree asked for in the last resolve (Navigation.swift).
    var toolbarEntries: [_ToolbarEntry] = []
    var navigationTitle: String?
    var toolbar: _ToolbarCoordinator?
    var chromeScheduled = false
    /// R562: a view of the tree is bound to a focus state (NSHostingView.followFocus).
    var followsFocus = false
    var matchesGeometry = false // (a view with matchedGeometryEffect was resolved)
    /// R562: the height of the window's title bar over the content (a window whose content reaches under a title bar without a title), see NSHostingView.safeTop.
    var safeTop: Double = 0
    /// R562: the height of the row of toolbar items at the bottom of a sheet, and that row (Presentation.swift).
    var safeBottom: Double = 0
    var sheetBar: NSHostingView<AnyView>?
    /// R562: whether the controller keeps its preferred size at the content's ideal size (otherwise that size is the one its presenter gave it).
    var preferredIsIdeal = false
    /// R562: the kinds of things the views of the tree take when they are dropped (DragDrop.swift).
    var dropTypes = Set<String>()
    /// R532: whether the last resolve ran in a dark appearance (a change resolves the tree again).
    var resolvedDark: Bool?

    var changed: Bool { needsResolve || rootChanged || root == nil || !dirtyPaths.isEmpty }

    /// Something changed that has no place in the tree: everything is resolved again.
    func invalidate(file: StaticString = #fileID, line: UInt = #line) {
        traceWork("invalidate \(file):\(line) pending=\(scheduled)")
        needsResolve = true
        laterAll = passes
        schedule()
    }
    func schedule() {
        if scheduled { return }
        scheduled = true
        let queued = phaseBegin()
        DispatchQueue.main.async { [ref] in
            guard let self = ref.target else { return }
            self.phaseEnd("wait",queued)
            let t = self.phaseBegin()
            defer { self.phaseEnd("invalidate",t) }
            self.scheduled = false
            // A publisher announces a change before it makes it. A synchronous layout in between has seen the old
            // value: the same places are resolved again now.
            for (path, deep) in self.laterPaths { self.dirtyPaths[path] = deep || self.dirtyPaths[path] == true }
            self.laterPaths.removeAll(keepingCapacity: true)
            if let pass = self.laterAll, pass != self.passes { self.needsResolve = true }
            self.laterAll = nil
            self.view?.needsLayout = true
            // The layout tells what is to be drawn (NSHostingView.layoutRoot).
            if !_damageOn { self.view?.needsDisplay = true }
        }
    }
}

// MARK: - Resolve context

internal struct _Context {
    var env: EnvironmentValues
    var path: _Path
    let host: _Host
    /// The content of the custom modifiers around a view, with the node each was put in by.
    var modifierContent: [ObjectIdentifier: (resolve: (_Context) -> [_Element], from: _Node?)] = [:]
    /// The axis of the nearest enclosing stack (Spacer and Divider depend on it); nil outside stacks.
    var stackAxis: Axis?

    func child(_ id: Int) -> _Context { var c = self; c.path = path.appending(id); return c }
}

internal func _resolveAny(_ view: any View, _ ctx: _Context) -> [_Element] { _resolveView(view, ctx) }

internal func _resolveView<V: View>(_ view: V, _ ctx: _Context) -> [_Element] {
    if let primitive = V.self as? _PrimitiveView.Type {
        if primitive._holdsViews {
            let kept = _Kept(view)
            return withUnsafeMutablePointer(to: &kept.value) { primitive._resolve(at: UnsafeRawPointer($0), in: kept, ctx) }
        }
        return withUnsafePointer(to: view) { primitive._resolve(at: UnsafeRawPointer($0), in: ctx.host, ctx) }
    }
    if let representable = view as? any NSViewRepresentable { return representable._lbResolve(ctx) }
    if let representable = view as? any NSViewControllerRepresentable { return representable._lbResolve(ctx) }
    if V.Body.self == Never.self {
        _unsupported("primitive view \(V.self)")
        return []
    }
    if let node = _activeNode, node.host === ctx.host { return ctx.host.node(view, ctx) }
    return _resolveBody(view, ctx)
}

internal func _resolveView<V: View>(_ type: V.Type, at place: UnsafeRawPointer, in owner: AnyObject, _ ctx: _Context) -> [_Element] {
    if let primitive = type as? _PrimitiveView.Type { return primitive._resolve(at: place, in: owner, ctx) }
    return _resolveView(place.assumingMemoryBound(to: V.self).pointee, ctx)
}

/// Asks a view for its body and resolves that.
internal func _resolveBody<V: View>(_ view: V, _ ctx: _Context) -> [_Element] {
    var copy = view
    _installDynamicProperties(&copy, ctx)
    _trace("body \(V.self)")
    if let filter = _dumpFilter, "\(V.self)".contains(filter) {
        // LB_TRACE_SWIFTUI_DUMP=<type name part>: the view's stored properties, for diagnosis.
        var text = ""
        dump(copy, to: &text, maxDepth: _dumpDepth)
        let body = copy.body
        text += "LB_SWIFTUI_BODY \(type(of: body))\n"
        if _dumpBody { dump(body, to: &text, maxDepth: _dumpDepth) } // LB_TRACE_SWIFTUI_DUMP_BODY=1: also what it is made of
        _stderr("LB_SWIFTUI_DUMP \(V.self)\n" + text)
    }
    return _resolveView(copy.body, ctx.child(0))
}

internal func _resolveModifier<M: ViewModifier>(_ modifier: M, content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
    if let primitive = M.self as? _PrimitiveModifier.Type {
        return withUnsafePointer(to: modifier) { primitive._resolve(at: UnsafeRawPointer($0), content: content, ctx) }
    }
    if M.Body.self == Never.self {
        // R526: an EnvironmentalModifier resolves to another modifier in the current environment.
        if let resolved = _lbEnvironmental(modifier, content: content, ctx) { return resolved }
        _unsupported("modifier \(M.self) (its content is shown unmodified)")
        return content(ctx)
    }
    var copy = modifier
    _installDynamicProperties(&copy, ctx)
    var inner = ctx.child(1)
    inner.modifierContent[ObjectIdentifier(M.self)] = (content, _activeNode)
    return _resolveView(copy.body(content: _ViewModifier_Content<M>()), inner)
}

/// One element for a list of sibling elements: the list itself if it has exactly one, else an implicit VStack-less
/// group that overlays them (SwiftUI's rule for multiple children outside a container is container-specific).
internal func _single(_ elements: [_Element]) -> _Element {
    elements.count == 1 ? elements[0] : _ZStackElement(children: elements, alignment: .center)
}

/// A modifier around views. SwiftUI puts a modifier on each view of a list: on none (`if false`, EmptyView) there is nothing, not an
/// empty view with a place (and a divider) of its own.
internal func _each(_ elements: [_Element], _ path: _Path, _ make: (_Element, _Path) -> _Element) -> [_Element] {
    if elements.count == 1 { return [make(elements[0], path)] }
    return elements.enumerated().map { make($0.element, $0.offset == 0 ? path : path.appending(-7700 - $0.offset)) }
}
/// The same for a modifier that stands for all of the views together.
internal func _together(_ elements: [_Element], _ make: (_Element) -> _Element) -> [_Element] {
    elements.isEmpty ? [] : [make(_single(elements))]
}

// MARK: - Dynamic properties

/// Property wrappers whose storage this module connects to the host before `body` runs.
internal protocol _InstallableProperty {
    static func _install(at pointer: UnsafeMutableRawPointer, _ ctx: _Context)
}

// Type checks depend on the concrete metadata, not on a particular view value.
// Keep the original field positions in the state path even when skipping storage.
private struct _FieldInfo {
    let offset: Int
    let pathID: Int
    let type: Any.Type
    let installable: _InstallableProperty.Type?
}

private func _fields(of type: Any.Type, host: _Host) -> [_FieldInfo] {
    let key = ObjectIdentifier(type)
    if let cached = host.propertyFields[key] { return cached }
    var fields: [_FieldInfo] = []
    var position = -1
    _ = _forEachField(of: type, options: []) { _, offset, fieldType, _ in
        let wrapper = fieldType as? _InstallableProperty.Type
        if wrapper != nil || fieldType is DynamicProperty.Type {
            fields.append(_FieldInfo(offset: offset, pathID: position, type: fieldType, installable: wrapper))
        }
        position -= 1
        return true
    }
    host.propertyFields[key] = fields
    return fields
}

private func _installFields(_ fields: [_FieldInfo], at base: UnsafeMutableRawPointer, _ ctx: _Context, depth: Int) {
    for field in fields {
        if let installable = field.installable {
            installable._install(at: base + field.offset, ctx.child(field.pathID))
        } else if depth < 4 {
            _installFields(_fields(of: field.type, host: ctx.host), at: base + field.offset,
                           ctx.child(field.pathID), depth: depth + 1)
        }
    }
}

internal func _installDynamicProperties<T>(_ value: inout T, _ ctx: _Context) {
    let fields = _fields(of: T.self, host: ctx.host)
    if fields.isEmpty { return }
    withUnsafeMutablePointer(to: &value) { pointer in
        _installFields(fields, at: UnsafeMutableRawPointer(pointer), ctx, depth: 0)
    }
}

// MARK: - Layout protocol

internal struct _Proposal: Hashable {
    var width: CGFloat?
    var height: CGFloat?
    static let unspecified = _Proposal(width: nil, height: nil)
    init(width: CGFloat?, height: CGFloat?) { self.width = width; self.height = height }
    init(_ size: CGSize) { width = size.width; height = size.height }
}

internal class _Element {
    /// Position and size in the parent's coordinate space (origin top-left, y down).
    var frame = _rect(0, 0, 0, 0)
    var layoutPriority: Double = 0
    /// View traits written by modifiers (tag, tab item, list row settings, id), by key type.
    var traits: [ObjectIdentifier: Any] = [:]
    var children: [_Element] { [] }

    /// Called after layout with this element's origin in the hosting view: elements that own AppKit views
    /// (text fields, representables) move them there.
    func positionPlatformViews(_ origin: CGPoint, _ host: _Host) {
        for child in children {
            child.positionPlatformViews(CGPoint(x: origin.x + child.frame.origin.x, y: origin.y + child.frame.origin.y), host)
        }
    }
    /// Visits the elements under a point (own coordinates), front-most and deepest first.
    final func visit(at point: CGPoint, _ body: (_Element) -> Void) { visitPlaces(at: point) { element, _ in body(element) } }
    /// The same with the point in each element's own coordinates.
    func visitPlaces(at point: CGPoint, _ body: (_Element, CGPoint) -> Void) {
        guard _rect(0, 0, frame.size.width, frame.size.height)._contains(point) else { return }
        for child in children.reversed() {
            child.visitPlaces(at: CGPoint(x: point.x - child.frame.origin.x, y: point.y - child.frame.origin.y), body)
        }
        body(self, point)
    }
    /// Visits every element of the subtree.
    func walk(_ body: (_Element) -> Void) {
        body(self)
        for child in children { child.walk(body) }
    }

    func sizeThatFits(_ proposal: _Proposal) -> CGSize { _zeroSize }
    /// Takes the given rectangle and places its children inside it (in its own coordinates).
    func place(in rect: CGRect) { frame = rect }
    // What the comparison with the last picture asks (Damage.swift).
    /// The element draws something itself, or changes how its children are drawn.
    var paints: Bool { false }
    /// Drawn in the same size it looks like the other one (of the same class), apart from its children.
    func paintsLike(_ other: _Element) -> Bool { false }
    /// One colour (or one rectangular cut) from edge to edge: in another size, only the edges are drawn differently.
    var isEven: Bool { false }
    /// For traces: what is another one.
    func differs(from other: _Element) -> String { "" }
    /// How far it and its children (`below`) draw, in its own coordinates.
    func ink(_ below: CGRect) -> CGRect { paints ? _union(below, _wider(_rect(0, 0, frame.size.width, frame.size.height), 8)) : below }
    /// The children's coordinates to its own.
    var innerMap: _Map { _Map() }
    /// How much wider a change of a child shows.
    var reach: CGFloat { 0 }

    /// Draws with the current transform at this element's origin.
    func draw(_ dc: _DrawContext) {
        for child in children { dc.draw(child) }
    }
    /// The interactive element under the point (own coordinates), front-most first.
    func hit(_ point: CGPoint) -> _InteractiveElement? {
        for child in children.reversed() {
            let local = CGPoint(x: point.x - child.frame.origin.x, y: point.y - child.frame.origin.y)
            if let found = child.hit(local) { return found }
        }
        return nil
    }
    /// Spacing this element wants towards a neighbour in a stack; nil = the default.
    var preferredSpacing: CGFloat? { nil }

    /// Where a guide written by a view below lies in this element (from its leading or top edge) when it has the given size; nil = none is written.
    func guide(_ key: AlignmentKey, in size: CGSize) -> CGFloat? {
        guard !children.isEmpty else { return nil }
        let before = frame
        if before.size.width != size.width || before.size.height != size.height { place(in: _rect(before.origin.x, before.origin.y, size.width, size.height)) }
        let result = key._together(children.compactMap { child in
            child.guide(key, in: child.frame.size).map { $0 + (key._isVertical ? child.frame.origin.y : child.frame.origin.x) }
        })
        if before.size.width != size.width || before.size.height != size.height { place(in: before) }
        return result
    }
}

internal class _InteractiveElement: _Element {
    var path = _Path()
    func mouseDown(_ host: _Host) {}
    func mouseUp(_ host: _Host, inside: Bool) {}
    /// Whether the element reacts to a click with this click count and these modifier keys.
    func accepts(clickCount: Int, modifiers: EventModifiers) -> Bool { true }
}

/// An element with exactly one child that it lays out at its own origin and size unless overridden.
internal class _WrapperElement: _Element {
    let child: _Element
    init(_ child: _Element) {
        self.child = child
        super.init()
        layoutPriority = child.layoutPriority   // a trait: it reaches the stack through the modifiers around the view
        if !child.traits.isEmpty { traits = child.traits; traits[_accessibilityTraitID] = nil }   // (the others as well: the row background under a tap gesture)
    }
    override var children: [_Element] { [child] }
    override func sizeThatFits(_ proposal: _Proposal) -> CGSize { child.sizeThatFits(proposal) }
    override func place(in rect: CGRect) {
        frame = rect
        child.place(in: _rect(0, 0, rect.size.width, rect.size.height))
    }
    override var preferredSpacing: CGFloat? { child.preferredSpacing }
    /// Where the child lies as far as its guides are concerned (an offset does not move them).
    func childRect(_ size: CGSize) -> CGRect { _rect(0, 0, size.width, size.height) }
    override func guide(_ key: AlignmentKey, in size: CGSize) -> CGFloat? {
        let place = childRect(size)
        return child.guide(key, in: place.size).map { $0 + (key._isVertical ? place.origin.y : place.origin.x) }
    }
}

// MARK: - Drawing

internal final class _DrawContext {
    var opacity: CGFloat = 1

    func draw(_ element: _Element) {
        let origin = element.frame.origin
        if origin.x == 0 && origin.y == 0 { element.draw(self); return }
        NSGraphicsContext.saveGraphicsState()
        let transform = NSAffineTransform()
        transform.translateX(by: origin.x, yBy: origin.y)
        transform.concat()
        element.draw(self)
        NSGraphicsContext.restoreGraphicsState()
    }
}

// MARK: - Container elements

internal final class _ZStackElement: _Element {
    let items: [_Element]
    let alignment: Alignment
    init(children: [_Element], alignment: Alignment) { self.items = children; self.alignment = alignment }
    override var children: [_Element] { items }
    override func sizeThatFits(_ proposal: _Proposal) -> CGSize {
        var w: CGFloat = 0, h: CGFloat = 0
        for item in items {
            let s = item.sizeThatFits(proposal)
            w = max(w, s.width); h = max(h, s.height)
        }
        return CGSize(width: w, height: h)
    }
    override func place(in rect: CGRect) {
        frame = rect
        let proposal = _Proposal(rect.size)
        for item in items {
            let s = item.sizeThatFits(proposal)
            item.place(in: alignment._place(item, s, in: rect.size))
        }
    }
}

internal final class _StackElement: _Element {
    let items: [_Element]
    let axis: Axis
    let spacing: CGFloat?
    let crossAlignment: CGFloat   // 0 = leading/top, 0.5 = center, 1 = trailing/bottom
    let key: AlignmentKey?        // the guide its views meet on, when it is one that can be written
    @_HostLink private var owner: _Host?
    private var pass: UInt = 0
    private var measurements: [_Proposal: [CGSize]] = [:]
    private struct Asked: Hashable { let key: AlignmentKey, width: CGFloat, height: CGFloat }
    private var guides: [Asked: CGFloat?] = [:]
    convenience init(children: [_Element], axis: Axis, spacing: CGFloat?, key: AlignmentKey, owner: _Host? = nil) {
        self.init(children: children, axis: axis, spacing: spacing, crossAlignment: min(max(key._fraction, 0), 1), key: key, owner: owner)
    }
    init(children: [_Element], axis: Axis, spacing: CGFloat?, crossAlignment: CGFloat, key: AlignmentKey? = nil, owner: _Host? = nil) {
        self.key = key
        self.owner = owner
        self.items = children; self.axis = axis; self.spacing = spacing; self.crossAlignment = crossAlignment
    }
    override var children: [_Element] { items }

    private func gap(_ a: _Element, _ b: _Element) -> CGFloat {
        if let spacing = spacing { return spacing }
        if let s = a.preferredSpacing, let t = b.preferredSpacing { return max(s, t) }
        return a.preferredSpacing ?? b.preferredSpacing ?? 8
    }
    private func totalSpacing() -> CGFloat {
        var total: CGFloat = 0
        if items.count > 1 { for i in 1..<items.count { total += gap(items[i - 1], items[i]) } }
        return total
    }
    private func main(_ s: CGSize) -> CGFloat { axis == .horizontal ? s.width : s.height }
    private func cross(_ s: CGSize) -> CGFloat { axis == .horizontal ? s.height : s.width }
    private func proposal(main: CGFloat?, cross: CGFloat?) -> _Proposal {
        axis == .horizontal ? _Proposal(width: main, height: cross) : _Proposal(width: cross, height: main)
    }

    /// SwiftUI's stack algorithm: the least flexible children are asked first; each gets an equal share of what is left.
    private func sizes(_ p: _Proposal) -> [CGSize] {
        // Flexibility probes recurse through stacks. Reuse an identical proposal
        // only within this host's current layout or intrinsic-size request.
        guard let host = owner else { return measureChildren(p) }
        if host.measurementPass != pass {
            measurements.removeAll(keepingCapacity: true)
            guides.removeAll(keepingCapacity: true)
            pass = host.measurementPass
        }
        if let result = measurements[p] { return result }
        let result = measureChildren(p)
        if measurements.count < 12 && items.count <= 128 { measurements[p] = result }
        return result
    }

    private func measureChildren(_ p: _Proposal) -> [CGSize] {
        let mainProposal = axis == .horizontal ? p.width : p.height
        let crossProposal = axis == .horizontal ? p.height : p.width
        var result = [CGSize](repeating: _zeroSize, count: items.count)
        guard let available = mainProposal, available.isFinite, available > 0 else {
            for (i, item) in items.enumerated() { result[i] = item.sizeThatFits(proposal(main: mainProposal, cross: crossProposal)) }
            return result
        }
        var remaining = max(0, available - totalSpacing())
        // A flexible spacer can take arbitrarily much room, but it should
        // never starve a label or a nested stack with a finite minimum.
        let small = proposal(main: 0, cross: crossProposal)
        let large = proposal(main: .infinity, cross: crossProposal)
        let probes = items.map { item -> (minimum: CGFloat, flexibility: CGFloat) in
            let low = main(item.sizeThatFits(small))
            let high = main(item.sizeThatFits(large))
            return (low.isFinite ? max(0, low) : 0, high.isFinite ? max(0, high - low) : .infinity)
        }
        let order = items.indices.sorted { a, b in
            let pa = items[a].layoutPriority, pb = items[b].layoutPriority
            if pa != pb { return pa > pb }
            return probes[a].flexibility < probes[b].flexibility
        }
        // Reserve the minima of all later groups. Within a group offer
        // equal shares, clamped to leave each pending sibling its minimum.
        var reserved = probes.reduce(CGFloat.zero) { $0 + $1.minimum }
        var start = 0
        while start < order.count {
            let first = order[start]
            var end = start
            var groupMin: CGFloat = 0
            while end < order.count {
                let i = order[end]
                if items[i].layoutPriority != items[first].layoutPriority && end != start { break }
                if probes[i].flexibility.isFinite != probes[first].flexibility.isFinite { break }
                groupMin += probes[i].minimum
                end += 1
            }
            reserved = max(0, reserved - groupMin)
            // An unbounded container can contain a wrapping title and a
            // spacer. Prefer the whole title when all ideal sizes fit.
            // Compare siblings together so reversing their order is safe.
            var ideals: [CGFloat] = []
            if !probes[first].flexibility.isFinite && end - start > 1 && remaining > reserved + groupMin {
                let ideal = proposal(main: nil, cross: crossProposal)
                var total: CGFloat = 0
                for pos in start..<end {
                    let i = order[pos]
                    let length = max(probes[i].minimum, main(items[i].sizeThatFits(ideal)))
                    ideals.append(length)
                    total += length
                }
                if total <= remaining - reserved { groupMin = total }
                else { ideals.removeAll() }
            }
            for position in start..<end {
                let i = order[position]
                let budget = max(0, remaining - reserved)
                let floor = ideals.isEmpty ? probes[i].minimum : ideals[position - start]
                groupMin = max(0, groupMin - floor)
                let share = min(budget / CGFloat(end - position), budget - groupMin)
                let offer = max(floor, share)
                let size = items[i].sizeThatFits(proposal(main: offer, cross: crossProposal))
                if _LayoutTrace.enabled { _LayoutTrace.record(offer: offer, for: items[i]) }
                result[i] = size
                remaining = max(0, remaining - main(size))
            }
            start = end
        }
        return result
    }

    override func sizeThatFits(_ p: _Proposal) -> CGSize {
        let all = sizes(p)
        var length = totalSpacing(), thickness: CGFloat = 0
        for s in all { length += main(s); thickness = max(thickness, cross(s)) }
        if let lines = self.lines(all) { thickness = lines.above + lines.below }
        return axis == .horizontal ? CGSize(width: length, height: thickness) : CGSize(width: thickness, height: length)
    }

    /// Views that meet on a guide of their own: where it lies in each, the most any has before and behind it. nil: the standard guides, which need no search.
    private func lines(_ all: [CGSize]) -> (guides: [CGFloat], above: CGFloat, below: CGFloat)? {
        guard let key = key, key._mayBeWritten, !items.isEmpty else { return nil }
        let guides = zip(items, all).map { $0._guide(key, in: $1) }
        var above = -CGFloat.infinity, below = -CGFloat.infinity
        for (guide, size) in zip(guides, all) { above = max(above, guide); below = max(below, cross(size) - guide) }
        return above.isFinite && below.isFinite ? (guides, above, below) : nil
    }
    private func rects(_ size: CGSize) -> [CGRect] {
        let all = sizes(_Proposal(size))
        let thickness = cross(size), lines = self.lines(all)
        var position: CGFloat = 0
        return items.indices.map { i in
            if i > 0 { position += gap(items[i - 1], items[i]) }
            let s = all[i]
            var offset = (thickness - cross(s)) * crossAlignment
            if let l = lines { offset = l.above - l.guides[i] + (thickness - l.above - l.below) * crossAlignment }
            defer { position += main(s) }
            return axis == .horizontal ? _rect(position, offset, s.width, s.height) : _rect(offset, position, s.width, s.height)
        }
    }
    override func guide(_ key: AlignmentKey, in size: CGSize) -> CGFloat? {
        let rects = self.rects(size)   // (first: it empties what was remembered in an earlier pass)
        let asked = Asked(key: key, width: size.width, height: size.height)
        if owner != nil, let known = guides[asked] { return known }
        let result = key._together(zip(items, rects).compactMap { item, rect in item.guide(key, in: rect.size).map { $0 + (key._isVertical ? rect.origin.y : rect.origin.x) } })
        if owner != nil, guides.count < 16 { guides[asked] = .some(result) }
        return result
    }

    override func place(in rect: CGRect) {
        frame = rect
        for (item, place) in zip(items, rects(rect.size)) { item.place(in: place) }
    }
}
