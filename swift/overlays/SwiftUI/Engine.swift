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
    var ids: [Int] = []
    func appending(_ id: Int) -> _Path { var p = self; p.ids.append(id); return p }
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

internal final class _Host {
    private let bucket: _PhaseBucket? = _phaseEnabled ? _PhaseBucket() : nil
    // Stamp the origin without logging any model values or user content.
    func traceWork(_ message: @autoclosure () -> String) {
        if _traceWork {
            _stderr("LB_UI_WORK \(ObjectIdentifier(self)) \(message())\n")
        }
    }
    weak var view: NSView?
    /// Persistent per-view storage: state boxes, subscriptions.
    var slots: [_Path: AnyObject] = [:]
    var touched = Set<_Path>()
    var measurementPass: UInt = 0
    // Identical font requests in one body pass share one resolved face.
    // Drop the table at the end so a registry change reaches the next pass.
    var resolvingFonts: [Font: NSFont] = [:]
    fileprivate var bindingFactories = Set<ObjectIdentifier>()
    fileprivate var propertyFields: [ObjectIdentifier: [_FieldInfo]] = [:]
    var symbolPaints: [String: _SymbolPaint] = [:]
    var previousLabels: [_Path: _TextElement] = [:]
    var currentLabels: [_Path: _TextElement] = [:]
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
    /// Window chrome the view tree asked for in the last resolve (Navigation.swift).
    var toolbarEntries: [_ToolbarEntry] = []
    var navigationTitle: String?
    var toolbar: _ToolbarCoordinator?
    var chromeScheduled = false

    func slot<T: AnyObject>(_ path: _Path, _ make: () -> T) -> T {
        touched.insert(path)
        if let existing = slots[path] as? T { return existing }
        let made = make()
        slots[path] = made
        return made
    }

    // A publisher sends *before* mutation. Re-read the selecting view's body on
    // the next turn or synchronous layout, never from inside the publisher.
    // Count pull-based inputs and collect refreshes for native leaves.
    var indirectInputs: UInt = 0
    var nativeUpdates: [() -> Bool] = []
    private var pendingSelection: _ObjectSubscription?
    private var checkingSelection = false
    // Measuring a new tree can clear needsResolve before the queued
    // display request runs. Preserve that request across later equal
    // selections, even if they are checked by a synchronous size read.
    private var pendingDisplay = false
    func unchangedSelection() -> Bool {
        guard let source = pendingSelection, !checkingSelection else { return false }
        pendingSelection = nil
        checkingSelection = true
        let same = source.sameSelection?() == true
        checkingSelection = false
        if !same || needsResolve || pendingSelection != nil {
            pendingDisplay = true
            needsResolve = true
            pendingSelection = nil
            return false
        }
        traceWork("unchanged selection")
        return true
    }

    func invalidate(from source: _ObjectSubscription? = nil, file: StaticString = #fileID, line: UInt = #line) {
        traceWork("invalidate \(file):\(line) pending=\(scheduled)")
        if !needsResolve, !resolving, !checkingSelection, let source = source,
           source.sameSelection != nil, pendingSelection == nil || pendingSelection === source {
            pendingSelection = source
        } else {
            pendingSelection = nil
            pendingDisplay = true
            needsResolve = true
        }
        if scheduled { return }
        scheduled = true
        let queued = phaseBegin()
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.phaseEnd("wait",queued)
            let t = self.phaseBegin()
            defer { self.phaseEnd("invalidate",t) }
            self.scheduled = false
            _ = self.unchangedSelection()
            guard self.pendingDisplay else { return }
            self.pendingDisplay = false
            self.view?.needsLayout = true
            self.view?.needsDisplay = true
        }
    }
}

// MARK: - Resolve context

internal struct _Context {
    var env: EnvironmentValues
    var path: _Path
    let host: _Host
    var modifierContent: [ObjectIdentifier: (_Context) -> [_Element]] = [:]
    /// The axis of the nearest enclosing stack (Spacer and Divider depend on it); nil outside stacks.
    var stackAxis: Axis?

    func child(_ id: Int) -> _Context { var c = self; c.path = path.appending(id); return c }
}

private func _selectedStorage<T>(_ body: T) -> AnyViewStorageBase? {
    if T.self == Optional<AnyView>.self { return (body as! Optional<AnyView>)?.storage }
    return (body as! AnyView).storage
}

private extension NSViewRepresentable {
    func registerUpdate(_ ctx: _Context) {
        // Only a plain input can be replayed as-is. Reinstallation of any
        // dynamic property or a missing coordinator requires a full pass.
        guard _fields(of: Self.self, host: ctx.host).isEmpty,
              let slot = ctx.host.slots[ctx.path] as? _RepresentableSlot<Self> else {
            ctx.host.indirectInputs &+= 1
            return
        }
        let env = ctx.env
        ctx.host.nativeUpdates.append { [weak slot] in
            guard let view = slot?.view, let coordinator = slot?.coordinator else { return false }
            let size = view.intrinsicContentSize
            self.updateNSView(view, context: Context(coordinator: coordinator, environment: env))
            return size == view.intrinsicContentSize
        }
    }
}

internal func _resolveAny(_ view: any View, _ ctx: _Context) -> [_Element] { _resolveView(view, ctx) }

internal func _resolveView<V: View>(_ view: V, _ ctx: _Context) -> [_Element] {
    if let primitive = view as? _PrimitiveView { return primitive._resolve(ctx) }
    if let representable = view as? any NSViewRepresentable {
        let elements = representable._lbResolve(ctx)
        representable.registerUpdate(ctx)
        return elements
    }
    if let representable = view as? any NSViewControllerRepresentable {
        ctx.host.indirectInputs &+= 1
        return representable._lbResolve(ctx)
    }
    if V.Body.self == Never.self {
        _unsupported("primitive view \(V.self)")
        return []
    }
    var copy = view
    _installDynamicProperties(&copy, ctx)
    _trace("body \(V.self)")
    if let filter = _dumpFilter, "\(V.self)".contains(filter) {
        // LB_TRACE_SWIFTUI_DUMP=<type name part>: the view's stored properties, for diagnosis.
        var text = ""
        dump(copy, to: &text, maxDepth: _dumpDepth)
        _stderr("LB_SWIFTUI_DUMP \(V.self)\n" + text)
    }
    let body = copy.body
    let candidate = V.Body.self == Optional<AnyView>.self || V.Body.self == AnyView.self
    let track = candidate && Thread.isMainThread
    let parent = track ? _SelectionReads.current : nil
    let reads = track ? _SelectionReads() : nil
    if track { _SelectionReads.current = reads }
    let nativeStart = ctx.host.nativeUpdates.count
    let before = ctx.host.indirectInputs
    let elements = _resolveView(body, ctx.child(0))
    if let reads = reads {
        _SelectionReads.current = parent
        parent?.include(reads)
    }
    // A view whose only dynamic input is a single ObservedObject can select
    // an already stored erased child. Compare storage identity, never type,
    // publisher identity, pixels or the value of an arbitrary closure.
    if let reads = reads, !reads.unsupported, before == ctx.host.indirectInputs {
        let fields = _fields(of: V.self, host: ctx.host)
        if fields.count == 1, let field = fields.first, field.type is _SelectionObserver.Type,
           let sub = ctx.host.slots[ctx.path.appending(field.pathID)] as? _ObjectSubscription {
            let previous = _selectedStorage(body)
            let selector = copy
            let updates = Array(ctx.host.nativeUpdates.dropFirst(nativeStart))
            let observation = _SelectionObservation()
            sub.sameSelection = { [weak host = ctx.host] in
                guard let host = host else { return false }
                return observation.refresh(host) {
                    guard previous === _selectedStorage(selector.body) else { return false }
                    for check in reads.checks where !check() { return false }
                    for refresh in updates where !refresh() { return false }
                    return true
                }
            }
        }
    }
    return elements
}

internal func _resolveModifier<M: ViewModifier>(_ modifier: M, content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
    if let primitive = modifier as? _PrimitiveModifier { return primitive._resolve(content: content, ctx) }
    if M.Body.self == Never.self {
        _unsupported("modifier \(M.self) (its content is shown unmodified)")
        return content(ctx)
    }
    var copy = modifier
    _installDynamicProperties(&copy, ctx)
    var inner = ctx.child(1)
    inner.modifierContent[ObjectIdentifier(M.self)] = content
    return _resolveView(copy.body(content: _ViewModifier_Content<M>()), inner)
}

/// One element for a list of sibling elements: the list itself if it has exactly one, else an implicit VStack-less
/// group that overlays them (SwiftUI's rule for multiple children outside a container is container-specific).
internal func _single(_ elements: [_Element]) -> _Element {
    elements.count == 1 ? elements[0] : _ZStackElement(children: elements, alignment: .center)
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
        // The only functional primitive we can revalidate is Binding<Bool>.
        // A stored factory can replace the binding independently of the
        // previous getter. Resolve that branch normally on a notification.
        if fieldType == (() -> Binding<Bool>).self ||
           fieldType == Optional<() -> Binding<Bool>>.self {
            host.bindingFactories.insert(key)
        }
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
    if !ctx.host.bindingFactories.isEmpty &&
       ctx.host.bindingFactories.contains(ObjectIdentifier(T.self)) {
        ctx.host.indirectInputs &+= 1
    }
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
    func visit(at point: CGPoint, _ body: (_Element) -> Void) {
        guard _rect(0, 0, frame.size.width, frame.size.height)._contains(point) else { return }
        for child in children.reversed() {
            child.visit(at: CGPoint(x: point.x - child.frame.origin.x, y: point.y - child.frame.origin.y), body)
        }
        body(self)
    }
    /// Visits every element of the subtree.
    func walk(_ body: (_Element) -> Void) {
        body(self)
        for child in children { child.walk(body) }
    }

    func sizeThatFits(_ proposal: _Proposal) -> CGSize { _zeroSize }
    /// Takes the given rectangle and places its children inside it (in its own coordinates).
    func place(in rect: CGRect) { frame = rect }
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
    init(_ child: _Element) { self.child = child }
    override var children: [_Element] { [child] }
    override func sizeThatFits(_ proposal: _Proposal) -> CGSize { child.sizeThatFits(proposal) }
    override func place(in rect: CGRect) {
        frame = rect
        child.place(in: _rect(0, 0, rect.size.width, rect.size.height))
    }
    override var preferredSpacing: CGFloat? { child.preferredSpacing }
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
            item.place(in: alignment._place(s, in: rect.size))
        }
    }
}

internal final class _StackElement: _Element {
    let items: [_Element]
    let axis: Axis
    let spacing: CGFloat?
    let crossAlignment: CGFloat   // 0 = leading/top, 0.5 = center, 1 = trailing/bottom
    private weak var owner: _Host?
    private var pass: UInt = 0
    private var measurements: [_Proposal: [CGSize]] = [:]
    init(children: [_Element], axis: Axis, spacing: CGFloat?, crossAlignment: CGFloat, owner: _Host? = nil) {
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
        return axis == .horizontal ? CGSize(width: length, height: thickness) : CGSize(width: thickness, height: length)
    }

    override func place(in rect: CGRect) {
        frame = rect
        let all = sizes(_Proposal(rect.size))
        let thickness = cross(rect.size)
        var position: CGFloat = 0
        for (i, item) in items.enumerated() {
            if i > 0 { position += gap(items[i - 1], item) }
            let s = all[i]
            let offset = (thickness - cross(s)) * crossAlignment
            if axis == .horizontal { item.place(in: _rect(position, offset, s.width, s.height)) }
            else { item.place(in: _rect(offset, position, s.width, s.height)) }
            position += main(s)
        }
    }
}
