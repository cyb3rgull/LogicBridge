// LogicBridge SwiftUI — DragDrop.swift
// R562: onDrag, onDrop and what goes with them, on AppKit's dragging (so drags pass between these views, the rest of Logic and Windows).
// The item providers are those of the companion library (item_provider.m).
import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import AppKit
import UniformTypeIdentifiers

// MARK: - Dropping

internal final class _DropElement: _WrapperElement {
    let path: _Path, types: [UTType], delegate: any DropDelegate
    init(_ child: _Element, path: _Path, types: [UTType], delegate: any DropDelegate) {
        self.path = path; self.types = types; self.delegate = delegate
        super.init(child)
    }
}
internal struct _DropModifier: ViewModifier, _PrimitiveModifier {
    let types: [UTType], delegate: any DropDelegate
    typealias Body = Never
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        ctx.host.wantDrops(of: types)
        return _each(content(ctx), ctx.path) { _DropElement($0, path: $1, types: types, delegate: delegate) }
    }
}

/// The drop target the pointer is over in one drag.
internal final class _DropState {
    var target: _DropElement?
    var refused: _Path?
    var info: DropInfo?
}

extension _Host {
    /// The kinds of things the views of this tree take; a view receives drags of the kinds it registered for.
    func wantDrops(of types: [UTType]) {
        var wanted = dropTypes
        for type in types { wanted.insert(type.identifier) }
        wanted.formUnion(["public.file-url", "NSFilenamesPboardType"])   // (a file is offered as what it is: DropInfo.itemProviders(for:))
        dropTypes = wanted
    }
}

/// LB_TRACE_SWIFTUI_DROP=1: who is offered a drop and what comes of it.
private let _traceDrops = ProcessInfo.processInfo.environment["LB_TRACE_SWIFTUI_DROP"] != nil
private func _tellDrop(_ text: @autoclosure () -> String) { if _traceDrops { _stderr("LB_SWIFTUI_DROP \(text())\n") } }

extension NSHostingView {
    internal final func _dropInfo(_ session: NSDraggingInfo, withData: Bool, at place: CGPoint) -> DropInfo {
        let providers = NSItemProvider._lbProviders(from: session.draggingPasteboard, withData: withData)
        return DropInfo(providers: providers, location: place)
    }
    /// The front-most view under the pointer that takes something of what is dragged, with the pointer's place in it.
    internal final func _dropTarget(_ session: NSDraggingInfo) -> (_DropElement, CGPoint)? {
        guard let root = _host.root else { return nil }
        let inView = convert(session.draggingLocation, from: nil)
        let point = CGPoint(x: inView.x - root.frame.origin.x, y: inView.y - root.frame.origin.y)
        let info = _dropInfo(session, withData: false, at: _zeroPoint)
        var found: (_DropElement, CGPoint)?
        root.visitPlaces(at: point) { element, place in
            if found == nil, let drop = element as? _DropElement, info.hasItemsConforming(to: drop.types) { found = (drop, place) }
        }
        return found
    }
    internal final func _dragMoved(_ session: NSDraggingInfo) -> UInt {
        let allowed = UInt(truncatingIfNeeded: session.draggingSourceOperationMask)   // ("every" has all bits set)
        guard let (element, place) = _dropTarget(session) else { _dragLeft(); return 0 }
        let state = _dropState ?? _DropState()
        _dropState = state
        let info = _dropInfo(session, withData: false, at: place)
        if state.target?.path != element.path {
            if let old = state.target, let last = state.info { old.delegate.dropExited(info: last) }
            state.target = nil
            if state.refused != element.path {
                let valid = element.delegate.validateDrop(info: info)
                _tellDrop("\(type(of: element.delegate)) at \(place) valid=\(valid) offered=\(info.providers.map { "\($0.registeredTypeIdentifiers)" }) wanted=\(element.types.map { $0.identifier })")
                guard valid else { state.refused = element.path; return 0 }
                state.refused = nil
                element.delegate.dropEntered(info: info)
            } else { return 0 }
        }
        state.target = element
        state.info = info
        guard let proposal = element.delegate.dropUpdated(info: info) else { return allowed & 1 != 0 ? 1 : allowed & 4 != 0 ? 4 : allowed & 16 }
        switch proposal.operation {
        case .copy: return allowed & 1 != 0 ? 1 : allowed & 4
        case .move: return allowed & 16 != 0 ? 16 : allowed & 4 != 0 ? 4 : allowed & 1
        case .cancel, .forbidden: return 0
        }
    }
    internal final func _dragLeft() {
        guard let state = _dropState else { return }
        _tellDrop("left")
        _dropState = nil
        if let old = state.target, let last = state.info { old.delegate.dropExited(info: last) }
    }
    internal final func _dropped(_ session: NSDraggingInfo) -> Bool {
        guard let state = _dropState, state.target != nil, let (element, place) = _dropTarget(session) else { _tellDrop("nobody takes it (target \(_dropState?.target != nil))"); _dragLeft(); return false }
        _dropState = nil
        let taken = element.delegate.performDrop(info: _dropInfo(session, withData: true, at: place))
        _tellDrop("\(type(of: element.delegate)) at \(place) taken=\(taken)")
        return taken
    }
}
// MARK: - Dragging out

internal final class _DragSourceElement: _WrapperElement {
    let path: _Path, data: () -> NSItemProvider, preview: AnyView?
    init(_ child: _Element, path: _Path, data: @escaping () -> NSItemProvider, preview: AnyView?) {
        self.path = path; self.data = data; self.preview = preview
        super.init(child)
    }
}
internal struct _DragSourceModifier: ViewModifier, _PrimitiveModifier {
    let data: () -> NSItemProvider, preview: AnyView?
    typealias Body = Never
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        _each(content(ctx), ctx.path) { _DragSourceElement($0, path: $1, data: data, preview: preview) }
    }
}
internal final class _DragWatchElement: _WrapperElement {
    let update: (DragSession) -> Void
    init(_ child: _Element, _ update: @escaping (DragSession) -> Void) { self.update = update; super.init(child) }
}
internal struct _DragWatchModifier: ViewModifier, _PrimitiveModifier {
    let update: (DragSession) -> Void
    typealias Body = Never
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        content(ctx).map { _DragWatchElement($0, update) }
    }
}

/// Tells AppKit what may be done with the dragged thing and the view how the drag ended. AppKit holds on to it for the drag.
internal final class _DragOrigin: NSObject {
    let watchers: [(DragSession) -> Void]
    static var current: _DragOrigin?
    init(_ watchers: [(DragSession) -> Void]) { self.watchers = watchers }
    func tell(_ phase: DragSession.Phase) { for watcher in watchers { watcher(DragSession(phase: phase)) } }
    @objc(draggingSession:sourceOperationMaskForDraggingContext:)
    func mask(_ session: AnyObject, _ context: Int) -> UInt { 1 | 4 | 16 }   // copy, generic, move
    @objc(draggingSession:willBeginAtPoint:)
    func begins(_ session: AnyObject, _ point: NSPoint) { tell(.active) }
    @objc(draggingSession:endedAtPoint:operation:)
    func ended(_ session: AnyObject, _ point: NSPoint, _ operation: UInt) {
        tell(.ended(operation & 16 != 0 ? .move : operation & (1 | 4) != 0 ? .copy : .cancel))
        if _DragOrigin.current === self { _DragOrigin.current = nil }
    }
}

extension NSHostingView {
    /// The part of a view that can be dragged, under a press: remembered until the pointer has moved far enough.
    internal final func _pressDragSource(_ event: NSEvent, at point: CGPoint) {
        _dragPress = nil
        guard let root = _host.root else { return }
        var source: _DragSourceElement?, watchers: [(DragSession) -> Void] = [], place = _zeroPoint
        let start = CGPoint(x: point.x - root.frame.origin.x, y: point.y - root.frame.origin.y)
        root.visitPlaces(at: start) { element, inside in
            if source == nil, let found = element as? _DragSourceElement { source = found; place = inside }
            if let watch = element as? _DragWatchElement { watchers.append(watch.update) }
        }
        if let source = source { _dragPress = _DragPress(source: source, watchers: watchers, start: point, inside: place) }
    }
    /// Starts the drag of what was pressed once the pointer has moved four points.
    internal final func _startDrag(_ event: NSEvent) -> Bool {
        guard let press = _dragPress else { return false }
        let point = convert(event.locationInWindow, from: nil), dx = point.x - press.start.x, dy = point.y - press.start.y
        guard dx * dx + dy * dy >= 16 else { return false }
        _dragPress = nil
        let provider = press.source.data()
        guard let writer = provider._lbPasteboardWriter() else { return false }
        var frame = _rect(press.start.x - press.inside.x, press.start.y - press.inside.y, press.source.frame.size.width, press.source.frame.size.height)
        var image: NSImage?
        if let preview = press.source.preview, let drawn = ImageRenderer(content: preview).nsImage {
            image = drawn
            frame = _rect(press.start.x - drawn.size.width / 2, press.start.y - drawn.size.height / 2, drawn.size.width, drawn.size.height)
        } else if frame.size.width >= 1, frame.size.height >= 1 {
            let element = press.source.child, host = _host
            image = NSImage(size: frame.size, flipped: true) { _ in withExtendedLifetime(host) { _DrawContext().draw(element) }; return true }
        }
        guard frame.size.width >= 1, frame.size.height >= 1 else { return false }
        let item = NSDraggingItem(pasteboardWriter: writer)
        item.setDraggingFrame(frame, contents: image)
        let origin = _DragOrigin(press.watchers)
        _DragOrigin.current = origin
        origin.tell(.initial)
        guard beginDraggingSession(with: [item], event: event, source: origin) != nil else { _DragOrigin.current = nil; return false }
        NSItemProvider._lbDragStarted([provider])
        if let pressed = _host.pressed { _host.pressed = nil; _host.invalidate(pressed) }
        return true
    }
}
internal struct _DragPress {
    let source: _DragSourceElement, watchers: [(DragSession) -> Void], start: CGPoint, inside: CGPoint
}
// MARK: - Swift's additions to NSItemProvider (reached through missing_symbols.m)

extension NSItemProvider {
    @_silgen_name("LBSwiftLoadObject")
    @discardableResult
    public func _lbLoadObject<T: _ObjectiveCBridgeable>(ofClass: T.Type, completionHandler: @escaping (T?, Error?) -> Void) -> AnyObject {
        let kind = T._ObjectiveCType.self as AnyClass
        return _lbLoadObject(of: kind) { object, error in
            var value: T?
            if let object = object as? T._ObjectiveCType { T._forceBridgeFromObjectiveC(object, result: &value) }
            completionHandler(value, error)
        } as AnyObject
    }
    @_silgen_name("LBSwiftLoadFileRepresentation")
    @discardableResult
    public func _lbLoadFile(for type: UTType, openInPlace: Bool, completionHandler: @escaping @Sendable (URL?, Bool, Error?) -> Void) -> AnyObject {
        if openInPlace {
            return _lbLoadInPlaceFile(type.identifier) { url, inPlace, error in completionHandler(url as URL?, inPlace, error) } as AnyObject
        }
        return _lbLoadFile(type.identifier) { url, error in completionHandler(url as URL?, false, error) } as AnyObject
    }
}
