// LogicBridge SwiftUI — Hosting.swift
// NSHostingView and NSHostingController: where a SwiftUI view tree meets AppKit.
import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import AppKit
import Observation

// Optional per-size geometry trace. Keep user's text and control values out.
private let _frameTraceWidth = Double(ProcessInfo.processInfo.environment["LB_TRACE_SWIFTUI_FRAMES"] ?? "")
private func _frameTrace(_ e: _Element, depth: Int, limit: inout Int) {
    guard depth < 64, limit > 0 else { return }
    limit -= 1
    let r = e.frame
    let axis = (e as? _StackElement).map { $0.axis == .horizontal ? "H" : "V" } ?? ""
    _stderr("LB_UIFRAME \(String(repeating: " ", count: depth))\(axis)\(type(of: e)) \(r.origin.x),\(r.origin.y) \(r.size.width)x\(r.size.height) p=\(e.layoutPriority)\n")
    for child in e.children { _frameTrace(child, depth: depth+1, limit: &limit) }
}

// Each replay may read different Observable properties while yielding the
// same child and binding values. Replace the one-shot subscription instead
// of retaining every historical read. The private key belongs only to
// this replay. Changing it retires the previous tracking list, even if its
// application-side properties never change.
internal final class _SelectionObservation: Observable {
    private let registrar = ObservationRegistrar()
    private var key: Bool { false }
    private final class Ticket {}
    private var active: Ticket?

    private func retire() {
        guard active != nil else { return }
        active = nil
        registrar.withMutation(of: self, keyPath: \.key) {}
    }
    deinit { retire() }

    func refresh(_ host: _Host, _ check: () -> Bool) -> Bool {
        retire()
        let ticket = Ticket()
        active = ticket
        // A failed check leads to full resolution and slot replacement.
        // Leave retirement to that replacement, after this frame has
        // released its strong ticket, so cancellation cannot signal a change.
        return withObservationTracking {
            registrar.access(self, keyPath: \.key)
            return check()
        } onChange: { [weak host, weak ticket] in
            guard ticket != nil else { return }
            DispatchQueue.main.async { [weak host] in host?.invalidate() }
        }
    }
}

open class NSHostingView<Content: View>: NSView {
    public var rootView: Content {
        didSet { _host.invalidate() }
    }
    internal let _host = _Host()
    /// Which of the root view's sizes the hosting view turns into layout constraints of its own.
    public var sizingOptions: NSHostingSizingOptions = .standardBounds {
        didSet { invalidateIntrinsicContentSize() }
    }
    private var hoverArea: NSTrackingArea?
    private var hovered: [_Path: (Bool) -> Void] = [:]

    public required init(rootView: Content) {
        self.rootView = rootView
        super.init(frame: _rect(0, 0, 0, 0))
        _host.view = self
        _trace("NSHostingView<\(Content.self)> created")
    }

    public required init?(coder: NSCoder) {
        fatalError("SwiftUI (LogicBridge): NSHostingView cannot be decoded from a nib")
    }

    /// Decode the AppKit view while retaining the caller-supplied SwiftUI root.
    /// Subclass overrides need this designated initializer in the resilient vtable.
    public init?(coder: NSCoder, rootView: Content) {
        self.rootView = rootView
        super.init(coder: coder)
        _host.view = self
    }

    // MARK: resolve and layout

    // AppKit commonly calls layout, then draw for each dirty rectangle.
    // Only the draw path can reuse placement. Explicit layout and hit tests
    // must pick up fresh binding values and current platform-view geometry.
    private var placedSize: CGSize?
    private var lastFrameTrace: CGSize?

    private func resolveIfNeeded() {
        let tCheck = _host.phaseBegin()
        let same = _host.unchangedSelection()
        if tCheck != 0 { _host.phaseEnd("selection",tCheck) }
        if same { return }
        guard _host.needsResolve || _host.root == nil, !_host.resolving else { return }
        placedSize = nil
        let t = _host.phaseBegin()
        defer { _host.phaseEnd("resolve",t) }
        _host.traceWork("resolve")
        _host.resolving = true
        _host.needsResolve = false
        _host.touched.removeAll()
        _host.nativeUpdates.removeAll(keepingCapacity: true)
        _host.toolbarEntries = []
        _host.navigationTitle = nil
        // The colour scheme follows the AppKit appearance the view draws with (a preferredColorScheme in the tree
        // sets that appearance on the hosting view, see Extras.swift).
        _host.baseEnvironment._colorScheme = _Appearance.isDark(effectiveAppearance) ? .dark : .light
        let ctx = _Context(env: _host.baseEnvironment, path: _Path(), host: _host)
        // Properties of @Observable models read while resolving are tracked (as SwiftUI does): a change to any of
        // them resolves the tree again on the main thread.
        let host = _host
        _host.root = withObservationTracking {
            _single(_resolveView(rootView, ctx))
        } onChange: { [weak host] in
            DispatchQueue.main.async { host?.invalidate() }
        }
        // State of views that are no longer in the tree goes away with them.
        _host.slots = _host.slots.filter { _host.touched.contains($0.key) }
        _host.nativeUpdates.removeAll(keepingCapacity: true)
        _host.resolvingFonts.removeAll(keepingCapacity: true)
        _host.previousLabels = _host.currentLabels
        _host.currentLabels = [:]
        _host.resolving = false
        // Toolbar and title change the window, which lays this view out again: done after the current pass.
        if !_host.chromeScheduled {
            _host.chromeScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self._host.chromeScheduled = false
                self._host.syncWindowChrome()
            }
        }
    }

    private func layoutRoot() {
        guard let root = _host.root else { return }
        let size = bounds.size
        _host.traceWork("place \(size.width)x\(size.height)")
        _host.measurementPass &+= 1
        let t = _host.phaseBegin()
        let fitted = root.sizeThatFits(_Proposal(size))
        _host.phaseEnd("measure",t)
        let place = _host.phaseBegin()
        root.place(in: Alignment.center._place(fitted, in: size))
        if let width = _frameTraceWidth, Double(size.width) >= width, size != lastFrameTrace {
            lastFrameTrace = size
            _stderr("LB_UIFRAME host \(Content.self) \(size.width)x\(size.height)\n")
            var limit = 512
            _frameTrace(root, depth: 0, limit: &limit)
        }
        _host.phaseEnd("place",place)
        let sync = _host.phaseBegin()
        _host.syncPlatformViews()
        _host.phaseEnd("platform",sync)
        placedSize = size
        let callbacks = _host.afterPlacement
        _host.afterPlacement.removeAll()
        let after = _host.phaseBegin()
        for callback in callbacks { callback() }
        if !callbacks.isEmpty { _host.phaseEnd("callbacks",after) }
    }

    open override var isFlipped: Bool { true }

    open override func layout() {
        super.layout()
        resolveIfNeeded()
        layoutRoot()
    }

    open override func setFrameSize(_ newSize: NSSize) {
        // Only a new size needs a new picture (layout sets the same size again and again).
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { placedSize = nil; needsDisplay = true }
    }

    open override var intrinsicContentSize: NSSize {
        resolveIfNeeded()
        placedSize = nil
        _host.measurementPass &+= 1
        let t = _host.phaseBegin()
        defer { _host.phaseEnd("intrinsic",t) }
        return _host.root?.sizeThatFits(.unspecified) ?? _zeroSize
    }

    open override var fittingSize: NSSize { intrinsicContentSize }

    open override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        _host.symbolPaints.removeAll()
        _host.invalidate()
    }

    // MARK: drawing

    open override func draw(_ dirtyRect: NSRect) {
        resolveIfNeeded()
        if placedSize != bounds.size || !_host.afterPlacement.isEmpty { layoutRoot() }
        guard let root = _host.root else { return }
        _host.traceWork("draw \(bounds.size.width)x\(bounds.size.height)")
        let dc = _DrawContext()
        let t = _host.phaseBegin()
        dc.draw(root)
        _host.phaseEnd("draw",t)
        _trace("NSHostingView<\(Content.self)> drew into \(bounds.size.width)x\(bounds.size.height)")
    }

    // MARK: events

    /// The event's location in the root element's coordinates.
    private func rootPoint(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        let origin = _host.root?.frame.origin ?? _zeroPoint
        return CGPoint(x: point.x - origin.x, y: point.y - origin.y)
    }

    private func interactive(at event: NSEvent) -> _InteractiveElement? {
        guard let root = _host.root else { return nil }
        let point = rootPoint(event)
        let modifiers = EventModifiers(event.modifierFlags)
        let first = root.hit(point)
        if let first = first, first.accepts(clickCount: event.clickCount, modifiers: modifiers) { return first }
        // The front-most element does not take this click (a double-click recogniser on a single click, say):
        // the next one under the pointer that does gets it.
        var fallback: _InteractiveElement?
        root.visit(at: point) { element in
            if fallback == nil, let candidate = element as? _InteractiveElement, candidate !== first,
               candidate.accepts(clickCount: event.clickCount, modifiers: modifiers) { fallback = candidate }
        }
        return fallback
    }

    // MARK: hover, context menus, scrolling, keys

    open override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = hoverArea { removeTrackingArea(old) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    private func updateHover(_ point: CGPoint?) {
        var now: [_Path: (Bool) -> Void] = [:]
        if let point = point, let root = _host.root {
            root.visit(at: point) { element in
                if let hover = element as? _HoverElement { now[hover.path] = hover.callback }
            }
        }
        for (path, callback) in hovered where now[path] == nil { callback(false) }
        for (path, callback) in now where hovered[path] == nil { callback(true) }
        hovered = now
    }

    open override func mouseMoved(with event: NSEvent) { updateHover(rootPoint(event)) }
    open override func mouseEntered(with event: NSEvent) { updateHover(rootPoint(event)) }
    open override func mouseExited(with event: NSEvent) { updateHover(nil) }

    open override func rightMouseDown(with event: NSEvent) {
        guard let root = _host.root else { return }
        var found: _ContextMenuElement?
        root.visit(at: rootPoint(event)) { element in
            if found == nil, let menu = element as? _ContextMenuElement { found = menu }
        }
        guard let source = found else { super.rightMouseDown(with: event); return }
        let menu = NSMenu(title: "")
        menu.autoenablesItems = false
        let actions = _MenuActions()
        _fill(menu: menu, from: source.items(), actions: actions)
        _popUp(menu, at: convert(event.locationInWindow, from: nil), in: _host)
        withExtendedLifetime(actions) {}
    }

    open override func scrollWheel(with event: NSEvent) {
        guard let root = _host.root else { return }
        var scrolled = false
        root.visit(at: rootPoint(event)) { element in
            if !scrolled, let scrollable = element as? _ScrollableElement { scrolled = scrollable.scroll(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY) }
        }
        if scrolled { placedSize = nil; needsLayout = true; needsDisplay = true } else { super.scrollWheel(with: event) }
    }

    open override var acceptsFirstResponder: Bool { true }

    private func deliverKey(_ event: NSEvent, phase: KeyPress.Phases) -> Bool {
        guard let root = _host.root, let characters = event.charactersIgnoringModifiers ?? event.characters, let first = characters.first else { return false }
        let press = KeyPress(phase: phase, key: KeyEquivalent(first), characters: event.characters ?? characters, modifiers: EventModifiers(event.modifierFlags))
        var handled = false
        root.walk { element in
            guard !handled, let key = element as? _KeyElement, key.phases.contains(phase) else { return }
            if let wanted = key.key, wanted != press.key { return }
            if case .handled = key.action(press) { handled = true }
        }
        if handled { _host.invalidate() }
        return handled
    }
    open override func keyDown(with event: NSEvent) {
        if !deliverKey(event, phase: event.isARepeat ? .repeat : .down) { super.keyDown(with: event) }
    }
    open override func keyUp(with event: NSEvent) {
        if !deliverKey(event, phase: .up) { super.keyUp(with: event) }
    }

    open override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var drags: [_DragSession] = []

    private func advanceDrag(_ event: NSEvent, ending: Bool = false) -> Bool {
        guard !drags.isEmpty else { return false }
        let t = _host.phaseBegin()
        defer { _host.phaseEnd("drag",t) }
        let point = convert(event.locationInWindow, from: nil)
        let sessions = drags
        if ending { drags = [] }
        var exclusive = false
        for session in sessions where session.update(point, ending: ending, timestamp: event._lbEventTimestamp) { exclusive = true }
        if exclusive && _host.pressed != nil { _host.pressed = nil; _host.invalidate() }
        return exclusive
    }

    open override func mouseDragged(with event: NSEvent) {
        if drags.isEmpty { super.mouseDragged(with: event); return }
        _ = advanceDrag(event)
    }

    open override func mouseDown(with event: NSEvent) {
        resolveIfNeeded()
        layoutRoot()
        drags = []
        let point = convert(event.locationInWindow, from: nil)
        let flags = EventModifiers(event.modifierFlags)
        var primary: _DragElement?
        _host.root?.visit(at: rootPoint(event)) { element in
            guard let drag = element as? _DragElement, drag.choices.contains(where: { $0.accepts(flags, event.clickCount) }) else { return }
            if drag.kind == "simultaneousGesture" { drags.append(_DragSession(drag, at: point, flags: flags, clicks: event.clickCount, host: _host)) }
            else if primary == nil || drag.kind == "highPriorityGesture" { primary = drag }
        }
        if let drag = primary { drags.append(_DragSession(drag, at: point, flags: flags, clicks: event.clickCount, host: _host)) }
        if advanceDrag(event) { return }
        // A click moves the keyboard focus to the focusable view under it.
        if let root = _host.root {
            var focus: _FocusElement?
            root.visit(at: rootPoint(event)) { element in
                if focus == nil, let candidate = element as? _FocusElement { focus = candidate }
            }
            if let focus = focus, _host.focusedPath != focus.path {
                _host.focusedPath = focus.path
                focus.onFocus?(true)
                window?.makeFirstResponder(self)
            }
        }
        guard let target = interactive(at: event) else { return }
        _host.pressed = target.path
        target.mouseDown(_host)
        _host.invalidate()
    }

    open override func mouseUp(with event: NSEvent) {
        _ = advanceDrag(event, ending: true)
        guard let pressed = _host.pressed else { return }
        // The tree may have been rebuilt since the press: find the element at the same place in the tree again.
        resolveIfNeeded()
        layoutRoot()
        let under = interactive(at: event)
        _host.pressed = nil
        if let under = under, under.path == pressed {
            under.mouseUp(_host, inside: true)
        }
        _host.invalidate()
    }
}

open class NSHostingController<Content: View>: NSViewController {
    public var rootView: Content {
        didSet { (view as? NSHostingView<Content>)?.rootView = rootView }
    }

    public init(rootView: Content) {
        self.rootView = rootView
        super.init(nibName: nil, bundle: nil)
    }

    public required init?(coder: NSCoder) {
        fatalError("SwiftUI (LogicBridge): NSHostingController cannot be decoded from a nib")
    }

    /// Decoding initializer whose root view comes from the caller (storyboard segue actions and subclasses that
    /// implement `init(coder:)` themselves). Subclasses override it, so it is a vtable entry of its own.
    public init?(coder: NSCoder, rootView: Content) {
        self.rootView = rootView
        super.init(coder: coder)
    }

    /// Which of the root view's sizes the controller turns into constraints of its view (`minSize`,
    /// `intrinsicContentSize`, `maxSize`: handled by the hosting view) and whether it keeps `preferredContentSize`
    /// in step with the content's ideal size.
    public var sizingOptions: NSHostingSizingOptions = .standardBounds {
        didSet { _applySizingOptions() }
    }

    private func _applySizingOptions() {
        guard isViewLoaded, let host = view as? NSHostingView<Content> else { return }
        host.sizingOptions = sizingOptions.intersection(.standardBounds)
        if sizingOptions.contains(.preferredContentSize) { preferredContentSize = host.intrinsicContentSize }
    }

    open override func loadView() {
        view = NSHostingView(rootView: rootView)
        _applySizingOptions()
    }

    public func sizeThatFits(in size: CGSize) -> CGSize {
        let host = view as? NSHostingView<Content>
        return host?.intrinsicContentSize ?? _zeroSize
    }
}
