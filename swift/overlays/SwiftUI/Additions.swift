// LogicBridge SwiftUI — Additions.swift
// Smaller pieces of the interface that Logic Pro's Sound Library window (MATower) uses: publisher subscriptions and
// tasks as Apple's frozen types, trimmed shapes, safe-area insets, list-editing traits, link buttons and a few
// accessibility, font and animation entry points. Stored layouts of @frozen types follow Apple's interface because
// client code builds them inline.
import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import AppKit
import Combine

// MARK: - onReceive

@frozen
public struct SubscriptionView<PublisherType: Publisher, Content: View>: View where PublisherType.Failure == Never {
    public var content: Content
    public var publisher: PublisherType
    public var action: (PublisherType.Output) -> Void
    @inlinable public init(content: Content, publisher: PublisherType, action: @escaping (PublisherType.Output) -> Void) {
        self.content = content
        self.publisher = publisher
        self.action = action
    }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension SubscriptionView: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        let content = self.content
        return _SubscriptionModifier(publisher: publisher, action: action)._resolve(content: { _resolveView(content, $0) }, ctx)
    }
}

// MARK: - task

@frozen
public struct _TaskModifier: ViewModifier {
    public var action: @Sendable () async -> Void
    public var priority: TaskPriority
    @inlinable public init(priority: TaskPriority, action: @escaping @Sendable () async -> Void) {
        self.priority = priority
        self.action = action
    }
    public typealias Body = Never
}
extension _TaskModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let priority = self.priority, action = self.action
        let _: _TaskSlot = ctx.host.slot(ctx.path.appending(-4200)) {
            let slot = _TaskSlot()
            slot.task = Task(priority: priority) { @MainActor in await action() }
            return slot
        }
        return content(ctx)
    }
}

/// `task(id:priority:_:)`: like `_TaskModifier`, and the task is cancelled and started again whenever `value` changes.
@frozen
public struct _TaskValueModifier<Value: Equatable>: ViewModifier {
    public var action: @Sendable () async -> Void
    public var priority: TaskPriority
    public var value: Value
    @inlinable public init(value: Value, priority: TaskPriority, action: @escaping @Sendable () async -> Void) {
        self.action = action
        self.priority = priority
        self.value = value
    }
    public typealias Body = Never
}
final class _TaskValueSlot<Value: Equatable> {
    var value: Value?
    var task: Task<Void, Never>?
    deinit { task?.cancel() }
}
extension _TaskValueModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let priority = self.priority, action = self.action
        let slot: _TaskValueSlot<Value> = ctx.host.slot(ctx.path.appending(-4201)) { _TaskValueSlot<Value>() }
        if slot.value != value {          // first appearance (nil) or a new identity value
            slot.task?.cancel()
            slot.value = value
            slot.task = Task(priority: priority) { @MainActor in await action() }
        }
        return content(ctx)
    }
}
extension View {
    @inlinable public func task<T: Equatable>(id value: T, priority: TaskPriority = .userInitiated,
                                              _ action: @escaping @Sendable () async -> Void) -> some View {
        modifier(_TaskValueModifier(value: value, priority: priority, action: action))
    }
}

// MARK: - Trimmed shapes

extension Path {
    /// The part of the outline between two fractions of its length (curves measured as short line segments).
    public func trimmedPath(from: CGFloat, to: CGFloat) -> Path {
        var result = Path()
        result.storage = .trimmed(TrimmedPath(path: self, from: max(0, min(1, from)), to: max(0, min(1, to))))
        return result
    }

    internal static func _trim(_ elements: [Element], from: CGFloat, to: CGFloat) -> [Element] {
        guard to > from else { return [] }
        // Flatten into subpaths of points.
        var subpaths: [[CGPoint]] = []
        var current: [CGPoint] = []
        var start = _zeroPoint, last = _zeroPoint
        func flush() { if current.count > 1 { subpaths.append(current) }; current = [] }
        for element in elements {
            switch element {
            case .move(let p): flush(); current = [p]; start = p; last = p
            case .line(let p): if current.isEmpty { current = [last] }; current.append(p); last = p
            case .quadCurve(let p, let c):
                if current.isEmpty { current = [last] }
                for i in 1...16 {
                    let t = CGFloat(i) / 16, u = 1 - t
                    current.append(CGPoint(x: u * u * last.x + 2 * u * t * c.x + t * t * p.x, y: u * u * last.y + 2 * u * t * c.y + t * t * p.y))
                }
                last = p
            case .curve(let p, let c1, let c2):
                if current.isEmpty { current = [last] }
                for i in 1...24 {
                    let t = CGFloat(i) / 24, u = 1 - t
                    let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
                    current.append(CGPoint(x: a * last.x + b * c1.x + c * c2.x + d * p.x, y: a * last.y + b * c1.y + c * c2.y + d * p.y))
                }
                last = p
            case .closeSubpath:
                if !current.isEmpty { current.append(start) }
                flush(); last = start
            }
        }
        flush()
        func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { ((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y)).squareRoot() }
        var total: CGFloat = 0
        for sub in subpaths { for i in 1..<sub.count { total += distance(sub[i - 1], sub[i]) } }
        guard total > 0 else { return [] }
        let lo = from * total, hi = to * total
        var out: [Element] = []
        var walked: CGFloat = 0
        for sub in subpaths {
            var open = false
            for i in 1..<sub.count {
                let a = sub[i - 1], b = sub[i], length = distance(a, b)
                let s0 = walked, s1 = walked + length
                walked = s1
                if s1 <= lo || s0 >= hi || length == 0 { open = false; continue }
                let t0 = max(0, (lo - s0) / length), t1 = min(1, (hi - s0) / length)
                let p0 = CGPoint(x: a.x + (b.x - a.x) * t0, y: a.y + (b.y - a.y) * t0)
                let p1 = CGPoint(x: a.x + (b.x - a.x) * t1, y: a.y + (b.y - a.y) * t1)
                if !open { out.append(.move(to: p0)); open = true }
                out.append(.line(to: p1))
            }
        }
        return out
    }
}

@frozen
public struct _TrimmedShape<S: Shape>: Shape {
    public var shape: S
    public var startFraction: CGFloat
    public var endFraction: CGFloat
    @inlinable public init(shape: S, startFraction: CGFloat = 0, endFraction: CGFloat = 1) {
        self.shape = shape
        self.startFraction = startFraction
        self.endFraction = endFraction
    }
    public func path(in rect: CGRect) -> Path { shape.path(in: rect).trimmedPath(from: startFraction, to: endFraction) }
    public typealias AnimatableData = EmptyAnimatableData
    public typealias Body = _ShapeView<Self, ForegroundStyle>
}

extension Shape {
    @inlinable public func trim(from startFraction: CGFloat = 0, to endFraction: CGFloat = 1) -> some Shape {
        _TrimmedShape(shape: self, startFraction: startFraction, endFraction: endFraction)
    }
}

// MARK: - Safe-area insets

@frozen
public struct _InsetViewModifier<Content: View>: ViewModifier {
    @usableFromInline internal var content: Content
    /// Field order and types as in Apple's SDK (clients build this @frozen value inline): the alignment of the inset
    /// view along its edge is the last tuple element.
    @usableFromInline internal var properties: (regions: SafeAreaRegions, spacing: CGFloat?, edge: Edge, alignmentKey: AlignmentKey)
    @inlinable internal init(content: Content, edge: Edge, regions: SafeAreaRegions, spacing: CGFloat?, alignmentKey: AlignmentKey) {
        self.content = content
        properties = (regions, spacing, edge, alignmentKey)
    }
    public typealias Body = Never
}

/// The main content in the space the inset view leaves; the inset view along the edge at its ideal thickness.
internal final class _InsetElement: _Element {
    let main: _Element
    let inset: _Element
    let edge: Edge
    let spacing: CGFloat
    init(main: _Element, inset: _Element, edge: Edge, spacing: CGFloat) {
        self.main = main; self.inset = inset; self.edge = edge; self.spacing = spacing
    }
    override var children: [_Element] { [main, inset] }
    private var vertical: Bool { edge == .top || edge == .bottom }
    override func sizeThatFits(_ p: _Proposal) -> CGSize {
        if vertical {
            let i = inset.sizeThatFits(_Proposal(width: p.width, height: nil))
            let m = main.sizeThatFits(_Proposal(width: p.width, height: p.height.map { max(0, $0 - i.height - spacing) }))
            return CGSize(width: max(m.width, i.width), height: m.height + i.height + spacing)
        }
        let i = inset.sizeThatFits(_Proposal(width: nil, height: p.height))
        let m = main.sizeThatFits(_Proposal(width: p.width.map { max(0, $0 - i.width - spacing) }, height: p.height))
        return CGSize(width: m.width + i.width + spacing, height: max(m.height, i.height))
    }
    override func place(in rect: CGRect) {
        frame = rect
        let w = rect.size.width, h = rect.size.height
        if vertical {
            let i = inset.sizeThatFits(_Proposal(width: w, height: nil))
            let rest = max(0, h - i.height - spacing)
            let insetWidth = min(w, i.width)
            if edge == .top {
                inset.place(in: _rect((w - insetWidth) / 2, 0, insetWidth, i.height))
                main.place(in: _rect(0, i.height + spacing, w, rest))
            } else {
                main.place(in: _rect(0, 0, w, rest))
                inset.place(in: _rect((w - insetWidth) / 2, h - i.height, insetWidth, i.height))
            }
        } else {
            let i = inset.sizeThatFits(_Proposal(width: nil, height: h))
            let rest = max(0, w - i.width - spacing)
            let insetHeight = min(h, i.height)
            if edge == .leading {
                inset.place(in: _rect(0, (h - insetHeight) / 2, i.width, insetHeight))
                main.place(in: _rect(i.width + spacing, 0, rest, h))
            } else {
                main.place(in: _rect(0, 0, rest, h))
                inset.place(in: _rect(w - i.width, (h - insetHeight) / 2, i.width, insetHeight))
            }
        }
    }
}

extension _InsetViewModifier: _PrimitiveModifier {
    func _resolve(content main: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        var insetCtx = ctx.child(-5400)
        insetCtx.stackAxis = nil
        let inset = _single(_resolveView(content, insetCtx))
        return [_InsetElement(main: _single(main(ctx)), inset: inset, edge: properties.edge, spacing: properties.spacing ?? 0)]
    }
}

// MARK: - List editing traits

public struct IsDeleteDisabledTraitKey: _ViewTraitKey {
    public static var defaultValue: Bool { false }
}
public struct IsMoveDisabledTraitKey: _ViewTraitKey {
    public static var defaultValue: Bool { false }
}
public struct OnDeleteTraitKey: _ViewTraitKey {
    public static var defaultValue: ((IndexSet) -> Void)? { nil }
}

// MARK: - Link button style

public struct LinkButtonStyle: PrimitiveButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        _LinkButtonBody(configuration: configuration)
    }
}
/// A link: the label in the link colour, triggered by a click.
internal struct _LinkButtonBody: View {
    let configuration: PrimitiveButtonStyleConfiguration
    typealias Body = Never
    var body: Never { _primitiveBody(Self.self) }
}
extension _LinkButtonBody: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        var inner = ctx.child(0)
        inner.env.foregroundColor = Color(nsColor: .linkColor)
        let label = _single(_resolveView(configuration.label, inner))
        let configuration = self.configuration
        return [_ButtonElement(label, path: ctx.path, action: { configuration.trigger() })]
    }
}

// MARK: - Accessibility on an attached modifier

extension ModifiedContent where Modifier == AccessibilityAttachmentModifier {
    public func accessibilityLabel(_ label: Text) -> ModifiedContent<Content, AccessibilityAttachmentModifier> {
        var copy = self
        copy.modifier.info.label = label._string(EnvironmentValues())
        return copy
    }
    public func accessibilityValue<S: StringProtocol>(_ value: S) -> ModifiedContent<Content, AccessibilityAttachmentModifier> {
        var copy = self
        copy.modifier.info.value = String(value)
        return copy
    }
    public func accessibilityAddTraits(_ traits: AccessibilityTraits) -> ModifiedContent<Content, AccessibilityAttachmentModifier> {
        var copy = self
        copy.modifier.info.traits.formUnion(traits)
        return copy
    }
}

extension Text {
    public func accessibilityLabel(_ label: Text) -> Text {
        // A text's accessibility label is only read by assistive technologies, which this runtime does not serve.
        self
    }
}

// MARK: - Fonts, animations, buttons

extension Font {
    public enum Leading: Hashable {
        case standard
        case tight
        case loose
    }
    public func leading(_ leading: Leading) -> Font {
        if leading != .standard { _unsupported("Font.leading(.\(leading)) (lines keep the font's standard spacing)") }
        return self
    }
}

extension Animation {
    public func repeatForever(autoreverses: Bool = true) -> Animation {
        // Animations are not interpolated here (see withAnimation); the final state is shown.
        self
    }
}

extension Button where Label == Text {
    public init<S: StringProtocol>(_ title: S, role: ButtonRole?, action: @escaping () -> Void) {
        self.init(action: action) { Text(title) }
        self.role = role
    }
    public init(_ titleKey: LocalizedStringKey, role: ButtonRole?, action: @escaping () -> Void) {
        self.init(action: action) { Text(titleKey) }
        self.role = role
    }
}

// MARK: - NSViewControllerRepresentable

public struct NSViewControllerRepresentableContext<Representable: NSViewControllerRepresentable> {
    public let coordinator: Representable.Coordinator
    public private(set) var transaction: Transaction
    public private(set) var environment: EnvironmentValues
    internal init(coordinator: Representable.Coordinator, environment: EnvironmentValues) {
        self.coordinator = coordinator
        self.environment = environment
        transaction = Transaction()
    }
}

public protocol NSViewControllerRepresentable: View where Body == Never {
    associatedtype NSViewControllerType: NSViewController
    func makeNSViewController(context: Context) -> NSViewControllerType
    func updateNSViewController(_ nsViewController: NSViewControllerType, context: Context)
    func _resetNSViewController(_ nsViewController: NSViewControllerType, coordinator: Coordinator, destroy: () -> Void)
    static func dismantleNSViewController(_ nsViewController: NSViewControllerType, coordinator: Coordinator)
    associatedtype Coordinator = Void
    func makeCoordinator() -> Coordinator
    func _identifiedViewTree(in nsViewController: NSViewControllerType) -> _IdentifiedViewTree
    func sizeThatFits(_ proposal: ProposedViewSize, nsViewController: NSViewControllerType, context: Context) -> CGSize?
    static var _invalidatesSizeOnConstraintChanges: Bool { get }
    static func _layoutOptions(_ provider: NSViewControllerType) -> _PlatformViewRepresentableLayoutOptions
    typealias Context = NSViewControllerRepresentableContext<Self>
}

extension NSViewControllerRepresentable where Coordinator == Void {
    public func makeCoordinator() -> Coordinator { () }
}

extension NSViewControllerRepresentable {
    public func _resetNSViewController(_ nsViewController: NSViewControllerType, coordinator: Coordinator, destroy: () -> Void) { destroy() }
    public static func dismantleNSViewController(_ nsViewController: NSViewControllerType, coordinator: Coordinator) {}
    public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs { _ViewOutputs() }
    public static func _makeViewList(view: _GraphValue<Self>, inputs: _ViewListInputs) -> _ViewListOutputs { _ViewListOutputs() }
    public func _identifiedViewTree(in nsViewController: NSViewControllerType) -> _IdentifiedViewTree { .empty }
    public func sizeThatFits(_ proposal: ProposedViewSize, nsViewController: NSViewControllerType, context: Context) -> CGSize? { nil }
    public static var _invalidatesSizeOnConstraintChanges: Bool { true }
    public static func _layoutOptions(_ provider: NSViewControllerType) -> _PlatformViewRepresentableLayoutOptions { .propagatesContentSize }
    public var body: Never { _primitiveBody(Self.self) }
}

/// What a representable keeps while it is on screen: its view controller and coordinator.
internal final class _ControllerRepresentableSlot<R: NSViewControllerRepresentable> {
    var controller: R.NSViewControllerType?
    var coordinator: R.Coordinator?
    deinit {
        if let controller = controller, let coordinator = coordinator {
            controller.view.removeFromSuperview()
            R.dismantleNSViewController(controller, coordinator: coordinator)
        }
    }
}

extension NSViewControllerRepresentable {
    internal func _lbResolve(_ ctx: _Context) -> [_Element] {
        var copy = self
        _installDynamicProperties(&copy, ctx)
        let slot: _ControllerRepresentableSlot<Self> = ctx.host.slot(ctx.path) { _ControllerRepresentableSlot<Self>() }
        let coordinator: Coordinator
        if let existing = slot.coordinator { coordinator = existing } else {
            coordinator = copy.makeCoordinator()
            slot.coordinator = coordinator
        }
        let context = NSViewControllerRepresentableContext<Self>(coordinator: coordinator, environment: ctx.env)
        let controller: NSViewControllerType
        if let existing = slot.controller { controller = existing } else {
            controller = copy.makeNSViewController(context: context)
            slot.controller = controller
            _trace("NSViewControllerRepresentable \(Self.self) made \(type(of: controller))")
        }
        copy.updateNSViewController(controller, context: context)
        let representable = copy
        let view = controller.view
        return [_PlatformElement(view: view) { p in
            if let size = representable.sizeThatFits(ProposedViewSize(width: p.width, height: p.height), nsViewController: controller, context: context) {
                return size
            }
            let preferred = controller.preferredContentSize
            if preferred.width > 0 || preferred.height > 0 {
                return CGSize(width: preferred.width > 0 ? preferred.width : (p.width ?? 10),
                              height: preferred.height > 0 ? preferred.height : (p.height ?? 10))
            }
            let intrinsic = view.intrinsicContentSize
            return CGSize(width: intrinsic.width >= 0 ? intrinsic.width : (p.width ?? 10),
                          height: intrinsic.height >= 0 ? intrinsic.height : (p.height ?? 10))
        }]
    }
}
