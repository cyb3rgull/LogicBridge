// LogicBridge SwiftUI — Presentation.swift
// R562: alerts, sheets, the open panel, the search field of a window, and the endless progress displays. Alerts and sheets are AppKit's (NSAlert and window
// sheets), so they look as the ones the rest of Logic Pro shows.
import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import UniformTypeIdentifiers
import AppKit

// MARK: - Alerts

/// A button of an alert's actions, recorded instead of drawn.
internal final class _AlertButtonElement: _Element {
    let title: String, role: ButtonRole?, action: () -> Void, enabled: Bool, isDefault: Bool
    init(title: String, role: ButtonRole?, enabled: Bool, isDefault: Bool, action: @escaping () -> Void) {
        self.title = title; self.role = role; self.enabled = enabled; self.isDefault = isDefault; self.action = action
    }
    override func sizeThatFits(_ p: _Proposal) -> CGSize { _zeroSize }
}

internal struct _AlertAction {
    var title: String
    var role: ButtonRole?
    var isDefault = false
    var enabled = true
    var action: () -> Void
}

internal final class _AlertSlot {
    var alert: NSAlert?
    var pending = false
    /// Whether the view still wants it: an alert that is told to go before it came up does not come up.
    var wanted = false
    func close() {
        guard let alert = alert else { return }
        self.alert = nil
        if let parent = alert.window.sheetParent { parent.endSheet(alert.window) }
        alert.window.orderOut(nil)
    }
    deinit { close() }
}

internal struct _AlertModifier: ViewModifier, _PrimitiveModifier {
    let isPresented: Binding<Bool>
    /// Title, message and actions, asked for while the alert is to be shown.
    let content: (_Context) -> (title: String, message: String, actions: [_AlertAction])
    typealias Body = Never
    func _resolve(content inner: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let elements = inner(ctx)
        let slot: _AlertSlot = ctx.host.slot(ctx.path.appending(-5600)) { _AlertSlot() }
        slot.wanted = isPresented.wrappedValue
        guard slot.wanted else { if slot.alert != nil { DispatchQueue.main.async { [weak slot] in if let slot = slot, !slot.wanted { slot.close() } } }; return elements }
        guard slot.alert == nil, !slot.pending else { return elements }
        let (title, message, given) = content(ctx.child(-5610))
        // Without actions there is an "OK". The one that cancels comes last, and answers to Escape.
        let actions = given.isEmpty ? [_AlertAction(title: "OK", action: {})]
            : given.filter { $0.role != .cancel } + given.filter { $0.role == .cancel }
        let isPresented = self.isPresented
        slot.pending = true
        DispatchQueue.main.async { [host = ctx.host.ref, weak slot] in
            guard let slot = slot else { return }
            slot.pending = false
            guard slot.wanted, slot.alert == nil, let window = host.target?.view?.window else { return }
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = message
            for (index, action) in actions.enumerated() {
                let button = alert.addButton(withTitle: action.title)
                button.isEnabled = action.enabled
                if action.role == .cancel { button.keyEquivalent = "\u{1B}" }
                else if action.role == .destructive, index == 0 { button.keyEquivalent = "" }   // Return does not destroy
            }
            slot.alert = alert
            alert.beginSheetModal(for: window) { [weak slot] code in
                guard let slot = slot, slot.alert === alert else { return }
                slot.alert = nil
                let index = code - 1000
                if index >= 0 && index < actions.count { actions[index].action() }
                if isPresented.wrappedValue { isPresented.wrappedValue = false }
                host.target?.invalidate()
            }
        }
        return elements
    }
}

/// The buttons among the elements of an alert's `actions`.
internal func _alertActions<A: View>(_ view: A, _ ctx: _Context) -> [_AlertAction] {
    var inner = ctx.child(1)
    inner.stackAxis = nil
    inner.env._buttonStyle = _AnyButtonStyle(make: { label, role, _, action, c in
        [_AlertButtonElement(title: _plainText(of: _single(label.resolve(c))) ?? "", role: role, enabled: c.env._isEnabled,
                             isDefault: c.env[_DefaultActionKey.self], action: action)]
    }, primitive: true)
    var found: [_AlertAction] = []
    for element in _resolveView(view, inner) {
        element.walk { e in
            if let b = e as? _AlertButtonElement { found.append(_AlertAction(title: b.title, role: b.role, isDefault: b.isDefault, enabled: b.enabled, action: b.action)) }
            else if let b = e as? _ButtonElement { found.append(_AlertAction(title: _plainText(of: b) ?? "", role: nil, enabled: b.enabled, action: b.action)) }
            else if e is _PlatformElement { _unsupported("a text field or another control in an alert (only its buttons are shown)") }
        }
    }
    if let first = found.firstIndex(where: { $0.isDefault }), first > 0 { found.insert(found.remove(at: first), at: 0) }
    return found
}

/// All texts of a view, one line each.
internal func _alertText<M: View>(_ view: M, _ ctx: _Context) -> String {
    var lines: [String] = []
    for element in _resolveView(view, ctx.child(2)) { element.walk { if let text = $0 as? _TextElement { lines.append(text.string.string) } } }
    return lines.joined(separator: "\n")
}

extension View {
    internal func _alert<A: View, M: View>(_ title: Text, _ isPresented: Binding<Bool>, _ actions: @escaping () -> A, _ message: @escaping () -> M) -> some View {
        modifier(_AlertModifier(isPresented: isPresented) { ctx in
            (title._string(ctx.env), _alertText(message(), ctx), _alertActions(actions(), ctx))
        })
    }
    /// The closures of the public modifiers are asked at once, and only while the alert is to be shown.
    internal func _alertNow<A: View, M: View>(_ title: Text, _ isPresented: Binding<Bool>, _ actions: () -> A, _ message: () -> M) -> some View {
        let shown = isPresented.wrappedValue
        let a: A? = shown ? actions() : nil, m: M? = shown ? message() : nil
        return _alert(title, isPresented, { a }, { m })
    }
    internal func _alertNow<A: View, M: View, T>(_ title: Text, _ isPresented: Binding<Bool>, _ data: T?, _ actions: (T) -> A, _ message: (T) -> M) -> some View {
        let shown = isPresented.wrappedValue ? data : nil
        let a: A? = shown.map { actions($0) }, m: M? = shown.map { message($0) }
        // (without the data there is nothing to show)
        let gate = Binding<Bool>(get: { isPresented.wrappedValue && data != nil }, set: { isPresented.wrappedValue = $0 })
        return _alert(title, gate, { a }, { m })
    }
    internal func _alertNow(_ isPresented: Binding<Bool>, _ make: () -> Alert) -> some View {
        let alert: Alert? = isPresented.wrappedValue ? make() : nil
        return modifier(_AlertModifier(isPresented: isPresented) { ctx in
            guard let alert = alert else { return ("", "", []) }
            let roles: [ButtonRole?] = [nil, .cancel, .destructive]
            let actions = [alert.primary, alert.secondary].compactMap { $0 }.map { b in
                _AlertAction(title: b.label._string(ctx.env), role: roles[min(max(b.kind, 0), 2)], action: b.action ?? {})
            }
            return (alert.title._string(ctx.env), alert.message?._string(ctx.env) ?? "", actions)
        })
    }
}

// MARK: - Sheets

extension _Host {
    /// The toolbar items of a sheet stand in a row at its bottom: the one that confirms at the right end, the one that cancels before it, others at the left.
    func showSheetBar(in view: NSView) {
        let shownEntries = toolbarEntries.filter { $0.placement != ToolbarItemPlacement.principal.raw }
        var height = 0.0
        if let first = shownEntries.first {
            let confirms = [ToolbarItemPlacement.confirmationAction.raw, ToolbarItemPlacement.primaryAction.raw], cancels = ToolbarItemPlacement.cancellationAction.raw
            let confirm = shownEntries.filter { confirms.contains($0.placement) }, cancel = shownEntries.filter { $0.placement == cancels }
            let left = shownEntries.filter { !confirms.contains($0.placement) && $0.placement != cancels }
            let row = AnyView(HStack(spacing: 8) {
                ForEach(0..<left.count) { left[$0].view }
                Spacer(minLength: 0)
                ForEach(0..<cancel.count) { cancel[$0].view.keyboardShortcut(.cancelAction) }
                ForEach(0..<confirm.count) { confirm[$0].view.keyboardShortcut(.defaultAction) }
            }.padding(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16)))
            let bar: NSHostingView<AnyView>
            if let existing = sheetBar { bar = existing; bar._host.baseEnvironment = first.env; bar.rootView = row }
            else {
                bar = NSHostingView(rootView: row)
                bar._host.baseEnvironment = first.env
                sheetBar = bar
                view.addSubview(bar)
            }
            height = Double(ceil(max(bar.intrinsicContentSize.height, 1)))
        } else if let bar = sheetBar { bar.removeFromSuperview(); sheetBar = nil }
        guard height != safeBottom else { return }
        safeBottom = height
        invalidate()
        sheet?.fit()
    }
}

internal final class _SheetSlot {
    var window: NSWindow?
    var controller: NSHostingController<AnyView>?
    var pending = false
    var wanted = false
    var dismissed: (() -> Void)?
    /// The size of the window over which the sheet is shown.
    var room = _zeroSize

    func close() {
        guard let window = window else { return }
        let told = dismissed
        forget()
        if let parent = window.sheetParent { parent.endSheet(window) }
        window.orderOut(nil)
        told?()
    }
    func forget() {
        window = nil
        controller = nil
        dismissed = nil
    }
    /// The size of the sheet: what its content asks for. Content that asks for nothing of its own (a GeometryReader) gets most of the window below it.
    func wantedSize() -> CGSize {
        guard let controller = controller else { return _zeroSize }
        let size = controller.view.intrinsicContentSize, bar = ((controller.view as? NSHostingView<AnyView>)?._host.safeBottom ?? 0)
        var w = ceil(size.width), h = ceil(size.height - bar)
        if w <= 10 { w = max(320, (room.width * 0.86).rounded()) }
        if h <= 10 { h = max(240, (room.height * 0.86).rounded()) }
        return CGSize(width: w, height: h + bar)
    }
    /// The sheet is as large as its content asks to be; it stays centred below the edge it hangs from.
    func fit() {
        guard let window = window else { return }
        let wanted = wantedSize(), old = window.frame
        guard let content = window.contentView, content.frame.size.width != wanted.width || content.frame.size.height != wanted.height else { return }
        let dw = wanted.width - content.frame.size.width, dh = wanted.height - content.frame.size.height
        window.setFrame(_rect(old.origin.x - (dw / 2).rounded(), old.origin.y - dh, old.size.width + dw, old.size.height + dh), display: true)
    }
    deinit { dismissed = nil; close() }
}

internal struct _SheetModifier<Content: View>: ViewModifier, _PrimitiveModifier {
    let isPresented: Binding<Bool>
    let onDismiss: (() -> Void)?
    let content: () -> Content
    typealias Body = Never
    func _resolve(content inner: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let elements = inner(ctx)
        let slot: _SheetSlot = ctx.host.slot(ctx.path.appending(-5700)) { _SheetSlot() }
        slot.wanted = isPresented.wrappedValue
        guard slot.wanted else {
            if slot.window != nil { DispatchQueue.main.async { [weak slot] in if let slot = slot, !slot.wanted { slot.close() } } }
            return elements
        }
        let isPresented = self.isPresented
        var env = ctx.env
        env._misc["dismiss"] = { if isPresented.wrappedValue { isPresented.wrappedValue = false } } as () -> Void
        env._misc["isPresented"] = true
        let view = AnyView(content())
        slot.dismissed = onDismiss
        if let controller = slot.controller {
            controller.rootView = view
            (controller.view as? NSHostingView<AnyView>)?._host.baseEnvironment = env
            if slot.window != nil { DispatchQueue.main.async { [weak slot] in slot?.fit() } }
        } else {
            let controller = NSHostingController(rootView: view)
            (controller.view as? NSHostingView<AnyView>)?._host.baseEnvironment = env
            slot.controller = controller
        }
        guard slot.window == nil, !slot.pending else { return elements }
        slot.pending = true
        DispatchQueue.main.async { [host = ctx.host.ref, weak slot] in
            guard let slot = slot else { return }
            slot.pending = false
            guard slot.wanted, slot.window == nil, let parent = host.target?.view?.window, let controller = slot.controller else { return }
            slot.room = parent.contentView?.frame.size ?? parent.frame.size
            let host = controller.view
            (host as? NSHostingView<AnyView>)?._host.sheet = slot
            let fitted = slot.wantedSize()
            let window = NSWindow(contentRect: _rect(0, 0, fitted.width, fitted.height), styleMask: 1, backing: 2, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = host
            slot.window = window
            parent.beginSheet(window) { [weak slot] _ in
                guard let slot = slot, slot.window === window else { return }
                let told = slot.dismissed
                slot.forget()
                if isPresented.wrappedValue { isPresented.wrappedValue = false }
                told?()
            }
        }
        return elements
    }
}

// MARK: - The open panel

internal final class _ImporterSlot { var open = false }

internal struct _ImporterModifier: ViewModifier, _PrimitiveModifier {
    let isPresented: Binding<Bool>
    let types: [UTType]
    let several: Bool
    let onCompletion: (Result<[URL], Error>) -> Void
    typealias Body = Never
    func _resolve(content inner: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let slot: _ImporterSlot = ctx.host.slot(ctx.path.appending(-5800)) { _ImporterSlot() }
        if isPresented.wrappedValue, !slot.open {
            slot.open = true
            DispatchQueue.main.async {
                let panel = NSOpenPanel.panel()
                let folders = types.contains { ["public.folder", "public.directory"].contains($0.identifier) }
                let names = types.filter { !["public.folder", "public.directory", "public.item", "public.data", "public.content"].contains($0.identifier) }
                panel.canChooseDirectories = folders
                panel.canChooseFiles = !folders || types.count > 1
                panel.allowsMultipleSelection = several
                if !names.isEmpty, names.count + (folders ? 1 : 0) == types.count { panel.allowedFileTypes = names.map { $0.preferredFilenameExtension ?? $0.identifier } }
                let answer = panel.runModal()
                let urls = panel.urls
                slot.open = false
                if isPresented.wrappedValue { isPresented.wrappedValue = false }
                if answer == 1 { onCompletion(.success(urls)) }
            }
        }
        return inner(ctx)
    }
}

// MARK: - Return in a text field

internal struct _SubmitKey: EnvironmentKey { static var defaultValue: [(SubmitTriggers, () -> Void)] { [] } }

// MARK: - The search field of a window

internal struct _SearchField: View, _PrimitiveView {
    let text: Binding<String>
    let prompt: Text?
    typealias Body = Never
    var body: Never { _primitiveBody(Self.self) }
    func _resolve(_ ctx: _Context) -> [_Element] {
        let bridge: _TextFieldBridge = ctx.host.slot(ctx.path) { _TextFieldBridge(field: NSSearchField(frame: _rect(0, 0, 200, 22))) }
        bridge.text = text
        let submit = ctx.env[_SubmitKey.self]
        bridge.onCommit = { for (triggers, action) in submit where triggers.contains(.search) { action() } }
        bridge.hostView = ctx.host.view
        let field = bridge.field
        field.placeholderString = prompt?._string(ctx.env) ?? Text("Search")._string(ctx.env)
        if !bridge.editing, field.stringValue != text.wrappedValue { field.stringValue = text.wrappedValue }
        return [_PlatformElement(view: field) { _ in CGSize(width: 200, height: 22) }]
    }
}

internal struct _SearchableModifier: ViewModifier, _PrimitiveModifier {
    let text: Binding<String>
    let prompt: Text?
    typealias Body = Never
    func _resolve(content inner: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        _Node.markLeaks()
        let elements = inner(ctx)
        ctx.host.toolbarEntries.append(_ToolbarEntry(placement: ToolbarItemPlacement.automatic.raw, env: ctx.env, view: AnyView(_SearchField(text: text, prompt: prompt))))
        return elements
    }
}

// MARK: - Endless progress

/// A progress ring or bar that shows that something goes on: a view of its own that draws itself again, so that the views around it need not.
internal final class _ActivityView: NSView {
    var linear = false
    var tint = NSColor.controlAccentColor { didSet { if tint !== oldValue { needsDisplay = true } } }
    private var timer: Timer?
    private let began = CFAbsoluteTimeGetCurrent()
    override var isFlipped: Bool { true }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard window != nil else { return }
        let next = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
            guard let self = self, self.window != nil else { timer.invalidate(); return }
            if !self.isHiddenOrHasHiddenAncestor { self.needsDisplay = true }
        }
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }
    deinit { timer?.invalidate() }
    override func draw(_ dirtyRect: CGRect) {
        let t = CFAbsoluteTimeGetCurrent() - began, w = bounds.size.width, h = bounds.size.height
        if linear {
            NSColor.quaternaryLabelColor.setFill()
            NSBezierPath(roundedRect: _rect(0, h / 2 - 0.5, w, 1), xRadius: 0.5, yRadius: 0.5).fill()
            let length = w * 0.4, x = CGFloat((t / 1.6).truncatingRemainder(dividingBy: 1)) * (w + length) - length
            let from = max(0, x), to = min(w, x + length)
            tint.setFill()
            if to > from { NSBezierPath(roundedRect: _rect(from, h / 2 - 1.5, to - from, 3), xRadius: 1.5, yRadius: 1.5).fill() }
            return
        }
        // The ring of Windows 11: an arc that turns and grows and shrinks.
        let width = max(1.5, min(w, h) / 9), r = min(w, h) / 2 - width / 2, turn = t.truncatingRemainder(dividingBy: 2) / 2
        let sweep = 30 + 150 * (0.5 - 0.5 * cos(turn * 2 * .pi)), start = turn * 900 - 90
        let arc = NSBezierPath(), steps = max(6, Int(sweep / 8))
        for i in 0...steps {
            let a = (start + sweep * Double(i) / Double(steps)) * .pi / 180
            let p = CGPoint(x: w / 2 + r * CGFloat(cos(a)), y: h / 2 + r * CGFloat(sin(a)))
            if i == 0 { arc.move(to: p) } else { arc.line(to: p) }
        }
        arc.lineWidth = width
        arc.setValue(1, forKey: "lineCapStyle")
        arc.setValue(1, forKey: "lineJoinStyle")
        tint.setStroke()
        arc.stroke()
    }
}
