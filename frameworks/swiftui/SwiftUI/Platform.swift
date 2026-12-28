// LogicBridge SwiftUI — Platform.swift
// AppKit views inside SwiftUI (NSViewRepresentable), hosting options, previews.
import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import AppKit

/// An element that shows an AppKit view: the view becomes a subview of the hosting view at the element's place.
internal final class _PlatformElement: _Element {
    let view: NSView
    let sizing: (_Proposal) -> CGSize
    init(view: NSView, sizing: @escaping (_Proposal) -> CGSize) { self.view = view; self.sizing = sizing }
    override func sizeThatFits(_ p: _Proposal) -> CGSize { sizing(p) }
    override func positionPlatformViews(_ origin: CGPoint, _ host: _Host) {
        guard let parent = host.view else { return }
        let id = ObjectIdentifier(view)
        host.platformSeen.insert(id)
        if host.platformViews[id] == nil || view.superview !== parent {
            host.platformViews[id] = view
            parent.addSubview(view)
        }
        let target = _rect(origin.x, origin.y, frame.size.width, frame.size.height)
        if !_sameRect(view.frame, target) { view.frame = target }
    }
}

extension _Host {
    /// Places the AppKit views of the current tree and removes the ones whose elements are gone.
    func syncPlatformViews() {
        guard let root = root else { return }
        platformSeen.removeAll()
        root.positionPlatformViews(root.frame.origin, self)
        for (id, view) in platformViews where !platformSeen.contains(id) {
            view.removeFromSuperview()
            platformViews[id] = nil
        }
    }
}

public struct _PlatformViewRepresentableLayoutOptions: OptionSet {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let propagatesContentSize = _PlatformViewRepresentableLayoutOptions(rawValue: 1 << 0)
}
public enum _IdentifiedViewTree {
    case empty
}
public struct _LayoutTraits { @usableFromInline init() {} }
public struct _ProposedSize {
    internal var width: CGFloat?
    internal var height: CGFloat?
}

public struct NSViewRepresentableContext<View: NSViewRepresentable> {
    public let coordinator: View.Coordinator
    public private(set) var transaction: Transaction
    public private(set) var environment: EnvironmentValues
    internal init(coordinator: View.Coordinator, environment: EnvironmentValues) {
        self.coordinator = coordinator
        self.environment = environment
        transaction = Transaction()
    }
}

public protocol NSViewRepresentable: View where Body == Never {
    associatedtype NSViewType: NSView
    func makeNSView(context: Context) -> NSViewType
    func updateNSView(_ nsView: NSViewType, context: Context)
    func _resetNSView(_ nsView: NSViewType, coordinator: Coordinator, destroy: () -> Void)
    static func dismantleNSView(_ nsView: NSViewType, coordinator: Coordinator)
    associatedtype Coordinator = Void
    func makeCoordinator() -> Coordinator
    func _identifiedViewTree(in nsView: NSViewType) -> _IdentifiedViewTree
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSViewType, context: Context) -> CGSize?
    func _overrideSizeThatFits(_ size: inout CGSize, in proposedSize: _ProposedSize, nsView: NSViewType)
    func _overrideLayoutTraits(_ layoutTraits: inout _LayoutTraits, for nsView: NSViewType)
    static func _modifyBridgedViewInputs(_ inputs: inout _ViewInputs)
    static var _invalidatesSizeOnConstraintChanges: Bool { get }
    static func _layoutOptions(_ provider: NSViewType) -> _PlatformViewRepresentableLayoutOptions
    typealias Context = NSViewRepresentableContext<Self>
}

extension NSViewRepresentable where Coordinator == Void {
    public func makeCoordinator() -> Coordinator { () }
}

extension NSViewRepresentable {
    public func _resetNSView(_ nsView: NSViewType, coordinator: Coordinator, destroy: () -> Void) { destroy() }
    public static func dismantleNSView(_ nsView: NSViewType, coordinator: Coordinator) {}
    public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs { _ViewOutputs() }
    public static func _makeViewList(view: _GraphValue<Self>, inputs: _ViewListInputs) -> _ViewListOutputs { _ViewListOutputs() }
    public func _identifiedViewTree(in nsView: NSViewType) -> _IdentifiedViewTree { .empty }
    public func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSViewType, context: Context) -> CGSize? { nil }
    public func _overrideSizeThatFits(_ size: inout CGSize, in proposedSize: _ProposedSize, nsView: NSViewType) {}
    public func _overrideLayoutTraits(_ layoutTraits: inout _LayoutTraits, for nsView: NSViewType) {}
    public static func _modifyBridgedViewInputs(_ inputs: inout _ViewInputs) {}
    public static var _invalidatesSizeOnConstraintChanges: Bool { true }
    public static func _layoutOptions(_ provider: NSViewType) -> _PlatformViewRepresentableLayoutOptions { .propagatesContentSize }
    public var body: Never { _primitiveBody(Self.self) }
}

/// What a representable keeps while it is on screen: its view and coordinator. Dismantled when it leaves the tree.
internal final class _RepresentableSlot<R: NSViewRepresentable> {
    var view: R.NSViewType?
    var coordinator: R.Coordinator?
    deinit {
        if let view = view, let coordinator = coordinator {
            view.removeFromSuperview()
            R.dismantleNSView(view, coordinator: coordinator)
        }
    }
}

extension NSViewRepresentable {
    internal func _lbResolve(_ ctx: _Context) -> [_Element] {
        var copy = self
        _installDynamicProperties(&copy, ctx)
        let slot: _RepresentableSlot<Self> = ctx.host.slot(ctx.path) { _RepresentableSlot<Self>() }
        let coordinator: Coordinator
        if let existing = slot.coordinator { coordinator = existing } else {
            coordinator = copy.makeCoordinator()
            slot.coordinator = coordinator
        }
        let context = NSViewRepresentableContext<Self>(coordinator: coordinator, environment: ctx.env)
        let view: NSViewType
        if let existing = slot.view { view = existing } else {
            view = copy.makeNSView(context: context)
            slot.view = view
            _trace("NSViewRepresentable \(Self.self) made \(type(of: view))")
        }
        copy.updateNSView(view, context: context)
        let representable = copy
        return [_PlatformElement(view: view) { p in
            if let size = representable.sizeThatFits(ProposedViewSize(width: p.width, height: p.height), nsView: view, context: context) {
                return size
            }
            // No answer from the representable: the view's intrinsic size where it has one, the proposal otherwise.
            let intrinsic = view.intrinsicContentSize
            var size = CGSize(width: intrinsic.width >= 0 ? intrinsic.width : (p.width ?? 10),
                              height: intrinsic.height >= 0 ? intrinsic.height : (p.height ?? 10))
            representable._overrideSizeThatFits(&size, in: _ProposedSize(width: p.width, height: p.height), nsView: view)
            return size
        }]
    }
}

// MARK: - Hosting options

public struct NSHostingSizingOptions: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let minSize = NSHostingSizingOptions(rawValue: 1 << 0)
    public static let intrinsicContentSize = NSHostingSizingOptions(rawValue: 1 << 1)
    public static let maxSize = NSHostingSizingOptions(rawValue: 1 << 2)
    public static let preferredContentSize = NSHostingSizingOptions(rawValue: 1 << 3)
    public static let standardBounds: NSHostingSizingOptions = [.minSize, .intrinsicContentSize, .maxSize]
}

// MARK: - Previews (declarations only: previews are an Xcode feature and never run in the application)

public enum PreviewPlatform {
    case iOS
    case macOS
    case tvOS
    case watchOS
}
public protocol _PreviewProvider {
    static var _previews: Any { get }
    static var _platform: PreviewPlatform? { get }
}
public protocol PreviewProvider: _PreviewProvider {
    associatedtype Previews: View
    @ViewBuilder static var previews: Previews { get }
    static var platform: PreviewPlatform? { get }
}
extension PreviewProvider {
    public static var platform: PreviewPlatform? { nil }
    public static var _previews: Any { previews }
    public static var _platform: PreviewPlatform? { platform }
}
