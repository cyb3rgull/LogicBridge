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

internal let _limitsOn = ProcessInfo.processInfo.environment["LB_NO_HOSTING_MAX"] == nil // (R563)
internal let _fitTrace = ProcessInfo.processInfo.environment["LB_TRACE_UIFIT"] != nil
open class NSHostingView<Content: View>: NSView, _KeyReceiver {
    public var rootView: Content {
        didSet { _host.rootChanged = true; _host.schedule() }
    }
    internal let _host = _Host()
    private var wheel: _WheelMotion? // (R563)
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

    deinit { _host.tearDown() }

    // MARK: resolve and layout

    // AppKit commonly calls layout, then draw for each dirty rectangle.
    // Only the draw path can reuse placement. Explicit layout and hit tests
    // must pick up fresh binding values and current platform-view geometry.
    private var placedSize: CGSize?
    private var lastFrameTrace: CGSize?

    private func resolveIfNeeded() {
        updateSafeTop()
        // R532: colours resolved while building the tree (e.g. `.secondary` = labelColor at 50 %, which AppKit's
        // catalog colours resolve immediately) depend on the appearance: a changed appearance resolves again.
        let dark = _Appearance.isDark(effectiveAppearance)
        if let previous = _host.resolvedDark, previous != dark { _host.needsResolve = true; _host.redrawAll = true }
        guard _host.changed, !_host.resolving else { return }
        placedSize = nil
        let t = _host.phaseBegin()
        defer { _host.phaseEnd("resolve",t) }
        _host.traceWork("resolve")
        _host.resolving = true
        // The colour scheme follows the AppKit appearance the view draws with (a preferredColorScheme in the tree
        // sets that appearance on the hosting view, see Extras.swift).
        _host.baseEnvironment._colorScheme = _Appearance.isDark(effectiveAppearance) ? .dark : .light
        _host.resolvedDark = dark
        // R532: resolve in this view's effective appearance, as drawing does (AppKit's current drawing appearance),
        // so colours fixed during the resolve (catalog colours with an alpha) match the appearance they are drawn in.
        // Only once the view is in a view or window hierarchy: before that its appearance is AppKit's fallback.
        let scoped: NSAppearance? = (window != nil || superview != nil) ? effectiveAppearance : nil
        let view = rootView
        _AppearanceScope.run(scoped) { [self] in _host.update { _resolveView(view, $0) } }
        _host.resolvingFonts.removeAll(keepingCapacity: true)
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

    /// R562: in a window with a title bar whose content reaches under it (Logic's search field for plug-ins and tracks), the title bar covers the top of the
    /// hosting view: content begins below it, and the size the view asks for includes it. 32 points, the title bar of macOS 26, which Logic's own
    /// arithmetic (it takes 57 points off this size) expects.
    private func updateSafeTop() {
        var top = 0.0
        if let window = window, let content = window.contentView, content === self || superview === content,
           let style = (window.value(forKey: "styleMask") as? NSNumber)?.intValue, style & 0x800f == 0x8001 { top = 32 }   // titled, full-size content, no buttons
        guard _host.safeTop != top else { return }
        _host.safeTop = top; _host.needsResolve = true; placedSize = nil
    }

    /// R562: the keyboard goes to the text field whose focus state asks for it, and, when the content of a window appears, to its first text field that
    /// has one (AppKit gives a new window's keyboard to its first text field).
    private var wantedFocus: _Path?, appeared = false
    private func followFocus(_ root: _Element) {
        guard let window = window else { return }
        var target: _FocusElement?
        root.walk { if target == nil, let focus = $0 as? _FocusElement, focus.wantsFocus { target = focus } }
        if let target = target {
            guard wantedFocus != target.path else { return }
        } else {
            wantedFocus = nil
            guard !appeared, window.contentView === self || superview === window.contentView else { return }
            root.walk { element in
                guard target == nil, let focus = element as? _FocusElement, focus.onFocus != nil else { return }
                focus.walk { if ($0 as? _PlatformElement)?.view is NSTextField { target = focus } }
            }
        }
        appeared = true
        guard let focus = target else { return }
        wantedFocus = focus.path
        var field: NSView?
        focus.walk { if field == nil, let view = ($0 as? _PlatformElement)?.view, view is NSTextField { field = view } }
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.window === window else { return }
            self._host.focusedPath = focus.path
            _ = window.makeFirstResponder(field ?? self)
            if !focus.wantsFocus { focus.onFocus?(true) }
        }
    }

    private func layoutRoot() {
        guard let root = _host.root else { return }
        let size = CGSize(width: bounds.size.width, height: max(0, bounds.size.height - _host.safeTop - _host.safeBottom))
        _host.sheetBar?.frame = _rect(0, bounds.size.height - _host.safeBottom, bounds.size.width, _host.safeBottom)
        _host.traceWork("place \(size.width)x\(size.height)")
        _host.measurementPass &+= 1
        let t = _host.phaseBegin()
        let fitted = root.sizeThatFits(_Proposal(size))
        _host.phaseEnd("measure",t)
        let place = _host.phaseBegin()
        var placed = Alignment.center._place(fitted, in: size)
        placed.origin.y += _host.safeTop
        root.place(in: placed)
        _host.matchGeometry()
        if let width = _frameTraceWidth, Double(size.width) >= width, size != lastFrameTrace {
            lastFrameTrace = size
            _stderr("LB_UIFRAME host \(Content.self) \(size.width)x\(size.height)\n")
            var limit = 512
            _frameTrace(root, depth: 0, limit: &limit)
        }
        _host.phaseEnd("place",place)
        if _host.dropTypes != registeredDrops { registeredDrops = _host.dropTypes; register(forDraggedTypes: Array(registeredDrops)) }
        let sync = _host.phaseBegin()
        _host.syncPlatformViews()
        _host.phaseEnd("platform",sync)
        if _LayoutTrace.enabled { _LayoutTrace.dump(host: _host, root: root, size: size, name: "\(Content.self)") }
        placedSize = bounds.size
        if _host.followsFocus { followFocus(root) }
        if _verifyNodes, !_host.wholePass, _host.passes != _host.verifiedPass {
            _host.verify("\(Content.self)") {
                _host.needsResolve = true
                _host.resolving = true
                let view = rootView
                _AppearanceScope.run(window != nil || superview != nil ? effectiveAppearance : nil) { [self] in _host.update { _resolveView(view, $0) } }
                _host.resolving = false
                _host.measurementPass &+= 1
                if let root = _host.root { root.place(in: Alignment.center._place(root.sizeThatFits(_Proposal(size)), in: size)) }
                _host.matchGeometry()
                _host.syncPlatformViews()
            }
            _host.verifiedPass = _host.passes
        }
        if _damageOn {
            let rects = _host.damage()
            if let rects = rects, !_host.redrawAll {
                for r in rects {
                    let x = (r.origin.x - 1).rounded(.down), y = (r.origin.y - 1).rounded(.down)
                    setNeedsDisplay(_rect(x, y, (r._maxX + 1).rounded(.up) - x, (r._maxY + 1).rounded(.up) - y))
                }
            } else { needsDisplay = true }
            _host.redrawAll = false
        }
        let callbacks = _host.afterPlacement
        _host.afterPlacement.removeAll()
        let after = _host.phaseBegin()
        for callback in callbacks { callback() }
        if !callbacks.isEmpty { _host.phaseEnd("callbacks",after) }
        fitWindow()
    }

    open override var isFlipped: Bool { true }

    /// As the content of a window: a tree that needs more room than there is (a list that was unfolded) gets it, and what was added goes when it is not needed
    /// any more. The top edge stays, the middle as well. The window is another view's layout: done after this one.
    private var addedSize = CGSize(width: 0, height: 0), fittedPass: UInt = .max, fittedSheet = false
    private func fitWindow() {
        if _fitTrace { _stderr("LB_UI_FIT \(type(of: self)) options \(sizingOptions.rawValue) content \(window?.contentView === self) window \(window != nil) \(bounds.size) pass \(_host.passes) fitted \(fittedPass) sheet \(window?.sheetParent != nil) ideal \(_host.root?.sizeThatFits(.unspecified) ?? _zeroSize) wants \(_host.root?.sizeThatFits(_Proposal(bounds.size)) ?? _zeroSize)\n") }
        if let slot = _host.popover {
            guard slot.popover != nil, fittedPass != _host.passes else { return }
            fittedPass = _host.passes
            DispatchQueue.main.async { [weak self, weak slot] in if let self = self { slot?.fit(self) } }
            return
        }
        guard _host.sheet == nil, sizingOptions.contains(.minSize), window?.contentView === self, bounds.size.width > 1, bounds.size.height > 1, fittedPass != _host.passes || fittedSheet != (window?.sheetParent != nil) else { return }
        if !fittedSheet, window?.sheetParent != nil { _host.syncWindowChrome() }
        fittedPass = _host.passes; fittedSheet = window?.sheetParent != nil
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let window = self.window, window.contentView === self, let root = self._host.root else { return }
            // (A sheet, which nobody resizes by hand, is as large as its content would like to be, or as its presenter prefers.)
            let size = self.bounds.size, sheet = window.sheetParent != nil && self.sizingOptions.contains(.intrinsicContentSize)
            let bars = self._host.safeTop + self._host.safeBottom, given = window.contentViewController?.preferredContentSize ?? _zeroSize
            var least = root.sizeThatFits(sheet ? .unspecified : _Proposal(CGSize(width: size.width, height: max(0, size.height - bars))))
            least.height += bars
            if sheet, !self._host.preferredIsIdeal, given.width > 0, given.height > 0 { least = given }
            var width = max(0, least.width - size.width).rounded(.up), height = max(0, least.height - size.height).rounded(.up)
            if width == 0, sheet || self.addedSize.width > 0 { width = -min(sheet ? .infinity : self.addedSize.width, max(0, size.width - least.width).rounded(.down)) }
            if height == 0, sheet || self.addedSize.height > 0 { height = -min(sheet ? .infinity : self.addedSize.height, max(0, size.height - least.height).rounded(.down)) }
            guard width.isFinite, height.isFinite, abs(width) < 4000, abs(height) < 4000, width != 0 || height != 0 else { return }
            self.addedSize = CGSize(width: self.addedSize.width + width, height: self.addedSize.height + height)
            let frame = window.frame
            window.setFrame(_rect(frame.origin.x - (width / 2).rounded(), frame.origin.y - height, frame.size.width + width, frame.size.height + height), display: true)
        }
    }

    /// R563: ".maxSize". A root view that takes no more than a certain height or width keeps the hosting view from growing beyond it, as a constraint
    /// that is stronger than a window's wish to stay as it is: "Create New Track" is as high as its cards need. Views that take any size cost
    /// two measurements in their life; the others one whenever their tree has changed.
    private var mostWidth: NSLayoutConstraint?, mostHeight: NSLayoutConstraint?, mostPass: UInt = .max, mostTries = 0
    private func limitSize() {
        guard _limitsOn, sizingOptions.contains(.maxSize), window != nil, !translatesAutoresizingMaskIntoConstraints, mostTries < 2, mostPass != _host.passes || mostPass == 0 else { return }
        resolveIfNeeded()
        mostPass = _host.passes
        guard mostPass > 0, _host.root != nil else { return }
        let most = _sizeThatFits(_Proposal(width: .infinity, height: .infinity))
        if _fitTrace { _stderr("LB_UI_MOST \(type(of: self)) \(bounds.size) at most \(most)\n") }
        let wide = most.width.isFinite && most.width >= 1 && most.width < 10000, high = most.height.isFinite && most.height >= 1 && most.height < 10000
        mostTries = wide || high ? 0 : mostTries + 1
        func limit(_ kept: inout NSLayoutConstraint?, _ on: Bool, _ value: CGFloat, _ anchor: NSLayoutDimension) {
            guard on else { kept?.isActive = false; kept = nil; return }
            let whole = value.rounded(.up) + 0.8 // (a window has whole pixels, which are 0.8 points at 125 %)
            if let kept = kept { if kept.constant != whole { kept.constant = whole }; return }
            let made = anchor.constraint(lessThanOrEqualToConstant: whole)
            made.priority = NSLayoutConstraint.Priority(rawValue: 750)
            made.isActive = true
            kept = made
        }
        limit(&mostWidth, wide, most.width, widthAnchor)
        limit(&mostHeight, high, most.height, heightAnchor)
    }

    open override func updateConstraints() {
        limitSize()
        super.updateConstraints()
    }

    open override func layout() {
        super.layout()
        resolveIfNeeded()
        layoutRoot()
        if mostTries < 2, mostPass != _host.passes, _limitsOn, sizingOptions.contains(.maxSize), !translatesAutoresizingMaskIntoConstraints {
            DispatchQueue.main.async { [weak self] in self?.needsUpdateConstraints = true }
        }
    }

    open override func setFrameSize(_ newSize: NSSize) {
        // Only a new size needs a new picture (layout sets the same size again and again).
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        guard changed else { return }
        placedSize = nil
        // A view with a layer keeps its picture while it is resized step by step (AppKit marks it when it does not): the layout then
        // tells what has another place (layoutRoot).
        if !_damageOn || perform(Selector(("layer"))) == nil { _host.redrawAll = true; needsDisplay = true }
    }
    /// For AppKit's LBKeepResized: after each step this view marks all that is drawn differently.
    @objc func _lbTellsDamage() {}

    open override var intrinsicContentSize: NSSize { _sizeThatFits(.unspecified) }

    /// R562: the size the root view chooses for a proposal (a controller's sizeThatFits(in:) proposes the size it is given).
    internal final func _sizeThatFits(_ proposal: _Proposal) -> CGSize {
        resolveIfNeeded()
        placedSize = nil
        _host.measurementPass &+= 1
        let t = _host.phaseBegin()
        defer { _host.phaseEnd("intrinsic",t) }
        let bars = _host.safeTop + _host.safeBottom
        var wanted = _host.root?.sizeThatFits(_Proposal(width: proposal.width, height: proposal.height.map { max(0, $0 - bars) })) ?? _zeroSize
        wanted.height += _host.safeTop + _host.safeBottom
        return wanted
    }

    open override var fittingSize: NSSize { intrinsicContentSize }

    open override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        _host.symbolPaints.removeAll()
        _host.redrawAll = true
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
        guard _host.root != nil else { return }
        let motion = wheel ?? _WheelMotion { [weak self] point, dx, dy in self?.scrollContent(at: point, dx: dx, dy: dy) ?? false }
        wheel = motion
        if !motion.turn(event, at: rootPoint(event), pixel: 1 / max(1, window?.backingScaleFactor ?? 1)) { super.scrollWheel(with: event) }
    }
    private func scrollContent(at point: CGPoint, dx: CGFloat, dy: CGFloat) -> Bool {
        guard let root = _host.root, window != nil else { return false }
        var scrolled = false
        root.visit(at: point) { element in
            if !scrolled, let scrollable = element as? _ScrollableElement { scrolled = scrollable.scroll(dx: dx, dy: dy) }
        }
        if scrolled { _host.redrawAll = true; placedSize = nil; needsLayout = true; needsDisplay = true }
        return scrolled
    }

    open override var acceptsFirstResponder: Bool { true }

    private func deliverKey(_ event: NSEvent, phase: KeyPress.Phases) -> Bool {
        guard let characters = event.charactersIgnoringModifiers ?? event.characters, let first = characters.first else { return false }
        return deliver(KeyPress(phase: phase, key: KeyEquivalent(first), characters: event.characters ?? characters, modifiers: EventModifiers(event.modifierFlags)), phase)
    }
    func _receive(key: Character, modifiers: EventModifiers) -> Bool {
        deliver(KeyPress(phase: .down, key: KeyEquivalent(key), characters: String(key), modifiers: modifiers), .down)
    }
    private func deliver(_ press: KeyPress, _ phase: KeyPress.Phases) -> Bool {
        guard let root = _host.root else { return false }
        var handled = false
        root.walk { element in
            guard !handled, let key = element as? _KeyElement, key.phases.contains(phase) else { return }
            if let wanted = key.key, wanted != press.key { return }
            if case .handled = key.action(press) { handled = true }
        }
        if handled { _host.invalidate() }
        return handled
    }
    /// Presses the enabled button with this keyboard shortcut.
    private func pressShortcut(_ event: NSEvent) -> Bool {
        guard event.kind == 10, !event.isARepeat, let root = _host.root, !isHiddenOrHasHiddenAncestor,
              let first = (event.charactersIgnoringModifiers ?? event.characters)?.lowercased().first else { return false }
        let held = EventModifiers(event.modifierFlags).intersection([.command, .option, .control, .shift])
        let key: Character = first == "\u{3}" ? "\r" : first   // the enter key of the number pad
        var found: _ButtonElement?
        root.walk { element in
            guard found == nil, let shortcut = (element as? _ShortcutElement)?.shortcut, String(shortcut.key.character).lowercased().first == key,
                  shortcut.modifiers.intersection([.command, .option, .control, .shift]) == held else { return }
            if let button = (element as? _ShortcutElement)?.button, button.enabled { found = button }
        }
        guard let button = found else { return false }
        button.action()
        _host.invalidate()
        return true
    }
    private func leave(_ event: NSEvent) -> Bool {
        guard event.charactersIgnoringModifiers == "\u{1B}", let root = _host.root else { return false }
        var exit: (() -> Void)?
        root.walk { if exit == nil, let action = ($0 as? _ShortcutElement)?.exit { exit = action } }
        guard let action = exit else { return false }
        action()
        _host.invalidate()
        return true
    }
    open override func performKeyEquivalent(with event: NSEvent) -> Bool { pressShortcut(event) || super.performKeyEquivalent(with: event) }
    open override func keyDown(with event: NSEvent) {
        if !deliverKey(event, phase: event.isARepeat ? .repeat : .down), !pressShortcut(event), !leave(event) { super.keyDown(with: event) }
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
        if exclusive, let pressed = _host.pressed { _host.pressed = nil; _host.invalidate(pressed) }
        return exclusive
    }

    // R562: drags that pass over this view and those that start in it (DragDrop.swift).
    internal final var _dropState: _DropState?
    internal final var _dragPress: _DragPress?
    private var registeredDrops = Set<String>()
    @objc(_lbTakesDrag:) final func _lbTakesDrag(_ session: NSDraggingInfo) -> Bool {
        // The parts have to be in place: what was told of the drag may just have changed the tree.
        let changed = _host.changed
        resolveIfNeeded()
        if changed || placedSize != bounds.size { layoutRoot() }
        return _dropTarget(session) != nil
    }
    @objc(draggingEntered:) final func _lbDragEntered(_ session: NSDraggingInfo) -> UInt { _dropState = nil; return _dragMoved(session) }
    @objc(draggingUpdated:) final func _lbDragUpdated(_ session: NSDraggingInfo) -> UInt { _dragMoved(session) }
    @objc(draggingExited:) final func _lbDragExited(_ session: AnyObject?) { _dragLeft() }
    @objc(prepareForDragOperation:) final func _lbPrepareDrop(_ session: NSDraggingInfo) -> Bool { true }
    @objc(performDragOperation:) final func _lbPerformDrop(_ session: NSDraggingInfo) -> Bool { _dropped(session) }

    open override func mouseDragged(with event: NSEvent) {
        if _startDrag(event) { return }
        if drags.isEmpty { super.mouseDragged(with: event); return }
        _ = advanceDrag(event)
    }

    open override func mouseDown(with event: NSEvent) {
        resolveIfNeeded()
        layoutRoot()
        drags = []
        let point = convert(event.locationInWindow, from: nil)
        _pressDragSource(event, at: point)
        let flags = EventModifiers(event.modifierFlags)
        var primary: _DragElement?
        if _traceClicks {
            // LB_TRACE_SWIFTUI_CLICK=1: what lies under a click, front to back, and who takes it.
            var under: [String] = []
            _host.root?.visit(at: rootPoint(event)) { under.append("\(type(of: $0))") }
            _stderr("LB_SWIFTUI_CLICK \(type(of: self)) at \(rootPoint(event)) taken by \(interactive(at: event).map { "\(type(of: $0)) \($0.path)" } ?? "nobody"); under it: \(under.joined(separator: ", "))")
        }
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
        _host.invalidate(target.path)
    }

    open override func mouseUp(with event: NSEvent) {
        _dragPress = nil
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
        _host.invalidate(pressed)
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
        host._host.preferredIsIdeal = sizingOptions.contains(.preferredContentSize)
        if host._host.preferredIsIdeal { preferredContentSize = host.intrinsicContentSize }
    }

    open override func loadView() {
        view = NSHostingView(rootView: rootView)
        _applySizingOptions()
    }

    public func sizeThatFits(in size: CGSize) -> CGSize {
        (view as? NSHostingView<Content>)?._sizeThatFits(_Proposal(size)) ?? _zeroSize
    }
}
