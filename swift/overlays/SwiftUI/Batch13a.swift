// SwiftUI (LogicBridge) – API that Logic Pro 13's content browser (MAContentBrowserUI) uses: label, labeled-content
// and disclosure-group styles, Transition types, drag and drop declarations, presentation modifiers.
// Public names and signatures follow Apple's documented API (the mangled names must match); implementations are ours.
// Where the engine has no counterpart yet (alerts, panels, drag and drop) the modifier says so through _unsupported
// when it is exercised and leaves the view unchanged.
import Foundation
import AppKit
import UniformTypeIdentifiers

// MARK: - Label styles

public struct LabelStyleConfiguration {
    public struct Title: View {
        internal let source: _LabelSource
        public typealias Body = Never
        public var body: Never { _primitiveBody(Self.self) }
    }
    public struct Icon: View {
        internal let source: _LabelSource
        public typealias Body = Never
        public var body: Never { _primitiveBody(Self.self) }
    }
    internal let titleSource: _LabelSource
    internal let iconSource: _LabelSource
    public var title: Title { Title(source: titleSource) }
    public var icon: Icon { Icon(source: iconSource) }
}
extension LabelStyleConfiguration.Title: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { source.resolve(ctx) }
}
extension LabelStyleConfiguration.Icon: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { source.resolve(ctx) }
}

public protocol LabelStyle {
    associatedtype Body: View
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
    typealias Configuration = LabelStyleConfiguration
}
public struct IconOnlyLabelStyle: LabelStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { configuration.icon }
}
public struct TitleOnlyLabelStyle: LabelStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { configuration.title }
}
public struct TitleAndIconLabelStyle: LabelStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .center, spacing: 6) {
            configuration.icon
            configuration.title
        }
    }
}

internal struct _AnyLabelStyle {
    let make: (LabelStyleConfiguration, _Context) -> [_Element]
}
internal struct _LabelStyleModifier<S: LabelStyle>: ViewModifier, _PrimitiveModifier {
    let style: S
    typealias Body = Never
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        var inner = ctx
        let style = self.style
        inner.env._labelStyle = _AnyLabelStyle(make: { configuration, ctx in _resolveView(style.makeBody(configuration: configuration), ctx) })
        return content(inner)
    }
}
/// What `Label.body` is: the label as the environment's label style lays it out (icon before title by default).
internal struct _StyledLabel<Title: View, Icon: View>: View, _PrimitiveView {
    let title: Title
    let icon: Icon
    typealias Body = Never
    var body: Never { _primitiveBody(Self.self) }
    func _resolve(_ ctx: _Context) -> [_Element] {
        let title = self.title, icon = self.icon
        let configuration = LabelStyleConfiguration(titleSource: _LabelSource(resolve: { _resolveView(title, $0) }),
                                                    iconSource: _LabelSource(resolve: { _resolveView(icon, $0) }))
        let style = ctx.env._labelStyle ?? _AnyLabelStyle(make: { configuration, ctx in
            _resolveView(TitleAndIconLabelStyle().makeBody(configuration: configuration), ctx)
        })
        return style.make(configuration, ctx)
    }
}
extension View {
    public func labelStyle<S: LabelStyle>(_ style: S) -> some View { modifier(_LabelStyleModifier(style: style)) }
}

// MARK: - LabeledContent

public struct LabeledContentStyleConfiguration {
    public struct Label: View {
        internal let source: _LabelSource
        public typealias Body = Never
        public var body: Never { _primitiveBody(Self.self) }
    }
    public struct Content: View {
        internal let source: _LabelSource
        public typealias Body = Never
        public var body: Never { _primitiveBody(Self.self) }
    }
    public let label: Label
    public let content: Content
}
extension LabeledContentStyleConfiguration.Label: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { source.resolve(ctx) }
}
extension LabeledContentStyleConfiguration.Content: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { source.resolve(ctx) }
}
public protocol LabeledContentStyle {
    associatedtype Body: View
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
    typealias Configuration = LabeledContentStyleConfiguration
}
/// Label at the leading edge, value at the trailing edge.
public struct AutomaticLabeledContentStyle: LabeledContentStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .center, spacing: 8) {
            configuration.label
            Spacer(minLength: 8)
            configuration.content
        }
    }
}
internal struct _AnyLabeledContentStyle {
    let make: (LabeledContentStyleConfiguration, _Context) -> [_Element]
}
internal struct _LabeledContentStyleModifier<S: LabeledContentStyle>: ViewModifier, _PrimitiveModifier {
    let style: S
    typealias Body = Never
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        var inner = ctx
        let style = self.style
        inner.env._labeledContentStyle = _AnyLabeledContentStyle(make: { configuration, ctx in _resolveView(style.makeBody(configuration: configuration), ctx) })
        return content(inner)
    }
}
internal struct _StyledLabeledContent<Label: View, Content: View>: View, _PrimitiveView {
    let label: Label
    let content: Content
    typealias Body = Never
    var body: Never { _primitiveBody(Self.self) }
    func _resolve(_ ctx: _Context) -> [_Element] {
        let label = self.label, content = self.content
        let configuration = LabeledContentStyleConfiguration(label: .init(source: _LabelSource(resolve: { _resolveView(label, $0) })),
                                                             content: .init(source: _LabelSource(resolve: { _resolveView(content, $0) })))
        let style = ctx.env._labeledContentStyle ?? _AnyLabeledContentStyle(make: { configuration, ctx in
            _resolveView(AutomaticLabeledContentStyle().makeBody(configuration: configuration), ctx)
        })
        return style.make(configuration, ctx)
    }
}
public struct LabeledContent<Label, Content> {
    internal var label: Label
    internal var content: Content
}
extension LabeledContent: View where Label: View, Content: View {
    public init(@ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) {
        self.label = label()
        self.content = content()
    }
    public var body: some View { _StyledLabeledContent(label: label, content: content) }
}
extension View {
    public func labeledContentStyle<S: LabeledContentStyle>(_ style: S) -> some View { modifier(_LabeledContentStyleModifier(style: style)) }
}

// MARK: - DisclosureGroup

public struct DisclosureGroupStyleConfiguration {
    public struct Label: View {
        internal let source: _LabelSource
        public typealias Body = Never
        public var body: Never { _primitiveBody(Self.self) }
    }
    public struct Content: View {
        internal let source: _LabelSource
        public typealias Body = Never
        public var body: Never { _primitiveBody(Self.self) }
    }
    public let label: Label
    public let content: Content
    @Binding public var isExpanded: Bool
}
extension DisclosureGroupStyleConfiguration.Label: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { source.resolve(ctx) }
}
extension DisclosureGroupStyleConfiguration.Content: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { source.resolve(ctx) }
}
public protocol DisclosureGroupStyle {
    associatedtype Body: View
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
    typealias Configuration = DisclosureGroupStyleConfiguration
}
/// A disclosure triangle and the label in one row; the content below it, indented, while expanded.
public struct AutomaticDisclosureGroupStyle: DisclosureGroupStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(action: { configuration.isExpanded.toggle() }) {
                HStack(alignment: .center, spacing: 4) {
                    Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.right")
                    configuration.label
                }
            }
            .buttonStyle(PlainButtonStyle())
            if configuration.isExpanded {
                configuration.content.padding(.leading, 16)
            }
        }
    }
}
internal struct _AnyDisclosureGroupStyle {
    let make: (DisclosureGroupStyleConfiguration, _Context) -> [_Element]
}
internal struct _DisclosureGroupStyleModifier<S: DisclosureGroupStyle>: ViewModifier, _PrimitiveModifier {
    let style: S
    typealias Body = Never
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        var inner = ctx
        let style = self.style
        inner.env._disclosureGroupStyle = _AnyDisclosureGroupStyle(make: { configuration, ctx in _resolveView(style.makeBody(configuration: configuration), ctx) })
        return content(inner)
    }
}
internal struct _StyledDisclosureGroup<Label: View, Content: View>: View, _PrimitiveView {
    let label: Label
    let content: () -> Content
    let isExpanded: Binding<Bool>
    typealias Body = Never
    var body: Never { _primitiveBody(Self.self) }
    func _resolve(_ ctx: _Context) -> [_Element] {
        let label = self.label, content = self.content
        let configuration = DisclosureGroupStyleConfiguration(label: .init(source: _LabelSource(resolve: { _resolveView(label, $0) })),
                                                              content: .init(source: _LabelSource(resolve: { _resolveView(content(), $0) })),
                                                              isExpanded: isExpanded)
        let style = ctx.env._disclosureGroupStyle ?? _AnyDisclosureGroupStyle(make: { configuration, ctx in
            _resolveView(AutomaticDisclosureGroupStyle().makeBody(configuration: configuration), ctx)
        })
        return style.make(configuration, ctx)
    }
}
public struct DisclosureGroup<Label: View, Content: View>: View {
    internal var label: Label
    internal var content: () -> Content
    internal var binding: Binding<Bool>?
    @State private var ownExpanded = false

    public init(isExpanded: Binding<Bool>, @ViewBuilder content: @escaping () -> Content, @ViewBuilder label: () -> Label) {
        self.label = label()
        self.content = content
        self.binding = isExpanded
    }
    public init(@ViewBuilder content: @escaping () -> Content, @ViewBuilder label: () -> Label) {
        self.label = label()
        self.content = content
        self.binding = nil
    }
    public var body: some View {
        _StyledDisclosureGroup(label: label, content: content, isExpanded: binding ?? $ownExpanded)
    }
}
extension DisclosureGroup where Label == Text {
    public init<S: StringProtocol>(_ label: S, isExpanded: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) {
        self.init(isExpanded: isExpanded, content: content, label: { Text(label) })
    }
    public init<S: StringProtocol>(_ label: S, @ViewBuilder content: @escaping () -> Content) {
        self.init(content: content, label: { Text(label) })
    }
}
extension View {
    public func disclosureGroupStyle<S: DisclosureGroupStyle>(_ style: S) -> some View { modifier(_DisclosureGroupStyleModifier(style: style)) }
}

// MARK: - Transitions
// The engine inserts and removes views without animating them: a view in the tree is always in the identity phase.

public enum TransitionPhase: Hashable, Sendable {
    case willAppear
    case identity
    case didDisappear
    public var isIdentity: Bool { self == .identity }
    public var value: Double {
        switch self {
        case .willAppear: return -1
        case .identity: return 0
        case .didDisappear: return 1
        }
    }
}
public struct TransitionProperties: Sendable {
    public var hasMotion: Bool
    public init(hasMotion: Bool = true) { self.hasMotion = hasMotion }
}
public protocol Transition {
    associatedtype Body: View
    @ViewBuilder func body(content: Content, phase: TransitionPhase) -> Body
    static var properties: TransitionProperties { get }
    typealias Content = PlaceholderContentView<Self>
}
extension Transition {
    public static var properties: TransitionProperties { TransitionProperties() }
    public func combined<T: Transition>(with other: T) -> some Transition { _CombinedTransition(first: self, second: other) }
}
internal struct _CombinedTransition<First: Transition, Second: Transition>: Transition {
    let first: First
    let second: Second
    func body(content: Content, phase: TransitionPhase) -> some View {
        let inner = first.body(content: PlaceholderContentView<First>(resolve: content.resolve), phase: phase)
        return second.body(content: PlaceholderContentView<Second>(resolve: { _resolveView(inner, $0) }), phase: phase)
    }
}
public struct IdentityTransition: Transition {
    public init() {}
    public func body(content: Content, phase: TransitionPhase) -> some View { content }
}
public struct OpacityTransition: Transition {
    public init() {}
    public func body(content: Content, phase: TransitionPhase) -> some View { content.opacity(phase.isIdentity ? 1 : 0) }
}
public struct ScaleTransition: Transition {
    public var scale: Double
    public var anchor: UnitPoint
    public init(_ scale: Double, anchor: UnitPoint = .center) {
        self.scale = scale
        self.anchor = anchor
    }
    public func body(content: Content, phase: TransitionPhase) -> some View {
        content.scaleEffect(x: phase.isIdentity ? 1 : CGFloat(scale), y: phase.isIdentity ? 1 : CGFloat(scale), anchor: anchor)
    }
}
/// Moves in from the leading edge and out to the trailing edge; without motion the content is hidden outside the
/// identity phase.
public struct SlideTransition: Transition {
    public init() {}
    public func body(content: Content, phase: TransitionPhase) -> some View { content.opacity(phase.isIdentity ? 1 : 0) }
}
extension AnyTransition {
    public init<T: Transition>(_ transition: T) { self.init(name: "\(T.self)") }
}
@usableFromInline
internal struct TransitionTraitKey: _ViewTraitKey {
    @usableFromInline internal static var defaultValue: AnyTransition { .opacity }
}

// MARK: - Drag and drop

public enum DropOperation: Sendable {
    case cancel
    case forbidden
    case copy
    case move
}
public struct DropProposal: Sendable {
    public let operation: DropOperation
    public init(operation: DropOperation) { self.operation = operation }
}
public struct DropInfo {
    internal let providers: [NSItemProvider]
    public let location: CGPoint
    public func itemProviders(for contentTypes: [UTType]) -> [NSItemProvider] {
        providers.filter { provider in
            (provider.registeredTypeIdentifiers as? [String] ?? []).contains { identifier in
                contentTypes.contains { $0.identifier == identifier || (UTType(identifier)?.conforms(to: $0) ?? false) }
            }
        }
    }
    public func hasItemsConforming(to contentTypes: [UTType]) -> Bool { !itemProviders(for: contentTypes).isEmpty }
}
public protocol DropDelegate {
    func validateDrop(info: DropInfo) -> Bool
    func performDrop(info: DropInfo) -> Bool
    func dropEntered(info: DropInfo)
    func dropUpdated(info: DropInfo) -> DropProposal?
    func dropExited(info: DropInfo)
}
extension DropDelegate {
    public func validateDrop(info: DropInfo) -> Bool { true }
    public func dropEntered(info: DropInfo) {}
    public func dropUpdated(info: DropInfo) -> DropProposal? { nil }
    public func dropExited(info: DropInfo) {}
}
public struct DragSession {
    public enum Phase: Equatable {
        case initial
        case active
        case ended(DropOperation)
        case dataTransferCompleted
    }
    public var phase: Phase
}

public struct AlternatingRowBackgroundBehavior: Hashable, Sendable {
    internal let raw: Int
    public static let automatic = AlternatingRowBackgroundBehavior(raw: 0)
    public static let enabled = AlternatingRowBackgroundBehavior(raw: 1)
    public static let disabled = AlternatingRowBackgroundBehavior(raw: 2)
}

// MARK: - Modifiers

extension View {
    public func help<S: StringProtocol>(_ text: S) -> some View { modifier(_HelpModifier(text: Text(text))) }

    /// Row insets for the named edges; the other edges keep the list's own insets.
    public func listRowInsets(_ edges: Edge.Set, _ length: CGFloat?) -> some View {
        modifier(_ListRowEdgeInsetsModifier(edges: edges, length: length))
    }

    public func onDrop(of supportedContentTypes: [UTType], delegate: any DropDelegate) -> some View {
        _unsupported("onDrop(of:delegate:) (nothing can be dropped on the view)")
        return self
    }
    public func onDrag<V: View>(_ data: @escaping () -> NSItemProvider, @ViewBuilder preview: () -> V) -> some View {
        _unsupported("onDrag(_:preview:) (the view cannot be dragged)")
        return self
    }
    public func onDragSessionUpdated(_ onUpdate: @escaping (DragSession) -> Void) -> some View { self }   // no drags start here: nothing to report

    public func onModifierKeysChanged(mask: EventModifiers, initial: Bool, _ action: @escaping (EventModifiers, EventModifiers) -> Void) -> some View {
        _unsupported("onModifierKeysChanged (modifier key changes are not reported to the view)")
        return self
    }
    public func onTapGesture<C: CoordinateSpaceProtocol>(count: Int, coordinateSpace: C, perform action: @escaping (CGPoint) -> Void) -> some View {
        _unsupported("onTapGesture(count:coordinateSpace:perform:) (taps are recognised without their location)")
        return self
    }
    /// Swipe actions belong to trackpad swipes on list rows, which this runtime does not deliver.
    public func swipeActions<T: View>(edge: HorizontalEdge, allowsFullSwipe: Bool, @ViewBuilder content: () -> T) -> some View { self }

    public func fileImporter(isPresented: Binding<Bool>, allowedContentTypes: [UTType], allowsMultipleSelection: Bool,
                             onCompletion: @escaping (Result<[URL], Error>) -> Void) -> some View {
        if isPresented.wrappedValue { _unsupported("fileImporter (the open panel is not shown)") }
        return self
    }
    public func alert<A: View, M: View, T>(_ title: Text, isPresented: Binding<Bool>, presenting data: T?,
                                           @ViewBuilder actions: (T) -> A, @ViewBuilder message: (T) -> M) -> some View {
        if isPresented.wrappedValue { _unsupported("alert(_:isPresented:presenting:actions:message:) (the alert is not shown)") }
        return self
    }
    public func alert<S: StringProtocol, A: View, M: View, T>(_ title: S, isPresented: Binding<Bool>, presenting data: T?,
                                                              @ViewBuilder actions: (T) -> A, @ViewBuilder message: (T) -> M) -> some View {
        if isPresented.wrappedValue { _unsupported("alert(\"\(title)\", presenting:) (the alert is not shown)") }
        return self
    }
    public func alert<S: StringProtocol, A: View, T>(_ title: S, isPresented: Binding<Bool>, presenting data: T?,
                                                     @ViewBuilder actions: (T) -> A) -> some View {
        if isPresented.wrappedValue { _unsupported("alert(\"\(title)\", presenting:) (the alert is not shown)") }
        return self
    }
    /// The label for assistive technologies comes from a view here; this runtime records text labels only.
    public func accessibilityLabel<V: View>(@ViewBuilder content: (PlaceholderContentView<Self>) -> V) -> some View { self }

    public func presentationBackground<S: ShapeStyle>(_ style: S) -> some View { self }          // sheets are not presented
    public func interactiveDismissDisabled(_ isDisabled: Bool = true) -> some View { self }      // sheets are not presented
    public func alternatingRowBackgrounds(_ behavior: AlternatingRowBackgroundBehavior = .automatic) -> some View { self }  // rows are drawn without stripes
    public func navigationBarBackButtonHidden(_ hidesBackButton: Bool = true) -> some View { self }  // macOS draws no navigation bar back button
}

/// The insets a list row has when no modifier sets them.
internal let _listDefaultRowInsets = EdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)

internal struct _ListRowEdgeInsetsModifier: ViewModifier, _PrimitiveModifier {
    let edges: Edge.Set
    let length: CGFloat?
    typealias Body = Never
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let elements = content(ctx)
        guard let length = length else { return elements }
        let key = ObjectIdentifier(ListRowInsetsTraitKey.self)
        for element in elements {
            var insets = (element.traits[key] as? EdgeInsets?).flatMap { $0 } ?? _listDefaultRowInsets
            if edges.contains(.top) { insets.top = length }
            if edges.contains(.bottom) { insets.bottom = length }
            if edges.contains(.leading) { insets.leading = length }
            if edges.contains(.trailing) { insets.trailing = length }
            element.traits[key] = insets
        }
        return elements
    }
}
