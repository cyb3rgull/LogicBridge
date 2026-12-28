// SwiftUI (LogicBridge) – second part of the API Logic Pro 13's content browser uses (see Batch13a.swift): types that
// appear in its view type signatures. @frozen types have the field order of Apple's SDK (clients build them inline).
import Foundation
import AppKit

// MARK: - Transaction

public protocol TransactionKey {
    associatedtype Value
    static var defaultValue: Value { get }
    static func _valuesEqual(_ lhs: Value, _ rhs: Value) -> Bool
}
extension TransactionKey {
    public static func _valuesEqual(_ lhs: Value, _ rhs: Value) -> Bool { false }
}
extension TransactionKey where Value: Equatable {
    public static func _valuesEqual(_ lhs: Value, _ rhs: Value) -> Bool { lhs == rhs }
}

internal final class _TransactionValues: PropertyList.Element {
    var animation: Animation?
    var setsAnimation = false
    var disablesAnimations = false
    var setsDisablesAnimations = false
    var custom: [ObjectIdentifier: Any] = [:]
}
extension Transaction {
    private var _values: _TransactionValues? { plist.elements as? _TransactionValues }
    private mutating func _uniqueValues() -> _TransactionValues {
        let fresh = _TransactionValues()
        if let old = _values {
            fresh.animation = old.animation
            fresh.setsAnimation = old.setsAnimation
            fresh.disablesAnimations = old.disablesAnimations
            fresh.setsDisablesAnimations = old.setsDisablesAnimations
            fresh.custom = old.custom
        }
        plist.elements = fresh
        return fresh
    }
    public init(animation: Animation?) {
        self.init()
        self.animation = animation
    }
    public var animation: Animation? {
        get { _values?.animation }
        set {
            let values = _uniqueValues()
            values.animation = newValue
            values.setsAnimation = true
        }
    }
    public var disablesAnimations: Bool {
        get { _values?.disablesAnimations ?? false }
        set {
            let values = _uniqueValues()
            values.disablesAnimations = newValue
            values.setsDisablesAnimations = true
        }
    }
    public subscript<K: TransactionKey>(key: K.Type) -> K.Value {
        get { _values?.custom[ObjectIdentifier(key)] as? K.Value ?? K.defaultValue }
        set { _uniqueValues().custom[ObjectIdentifier(key)] = newValue }
    }
    internal func _same(as other: Transaction) -> Bool {
        if plist.elements === other.plist.elements { return true }
        guard let a = _values, let b = other._values else { return false }
        return a.animation == b.animation && a.setsAnimation == b.setsAnimation && a.disablesAnimations == b.disablesAnimations
            && a.setsDisablesAnimations == b.setsDisablesAnimations && _Same.table(a.custom, b.custom)
    }
    internal func _overlaying(_ override: Transaction) -> Transaction {
        guard let values = override._values else { return self }
        guard _values != nil else { return override }
        var result = self
        let merged = result._uniqueValues()
        if values.setsAnimation {
            merged.animation = values.animation
            merged.setsAnimation = true
        }
        if values.setsDisablesAnimations {
            merged.disablesAnimations = values.disablesAnimations
            merged.setsDisablesAnimations = true
        }
        merged.custom.merge(values.custom) { _, rhs in rhs }
        return result
    }
}

// Transaction values belong to the synchronous update on this thread.
// Restore the outer scope even when a nested operation throws.
private let _transactionScopeKey = "LogicBridge.SwiftUI.TransactionScope"
private final class _TransactionScope: NSObject {
    let value: Transaction
    init(_ value: Transaction) { self.value = value }
}
private var _mainTransaction: Transaction?
internal var _currentTransaction: Transaction {
    if pthread_main_np() != 0 { return _mainTransaction ?? Transaction() }
    return (Thread.current.threadDictionary[_transactionScopeKey] as? _TransactionScope)?.value ?? Transaction()
}
public func withTransaction<Result>(_ transaction: Transaction, _ body: () throws -> Result) rethrows -> Result {
    if pthread_main_np() != 0 {
        let previous = _mainTransaction
        _mainTransaction = transaction
        defer { _mainTransaction = previous }
        return try body()
    }
    guard let dictionary = Thread.current.threadDictionary else {
        return try body()
    }
    let previous = dictionary[_transactionScopeKey]
    dictionary[_transactionScopeKey] = _TransactionScope(transaction)
    defer {
        if let previous = previous { dictionary[_transactionScopeKey] = previous }
        else { dictionary.removeObject(forKey: _transactionScopeKey) }
    }
    return try body()
}
public func withTransaction<R, V>(_ keyPath: WritableKeyPath<Transaction, V>, _ value: V,
                                  _ body: () throws -> R) rethrows -> R {
    var transaction = _currentTransaction
    transaction[keyPath: keyPath] = value
    return try withTransaction(transaction, body)
}

@frozen
public struct _TransactionModifier: ViewModifier {
    public var transform: (inout Transaction) -> Void
    @inlinable public init(transform: @escaping (inout Transaction) -> Void) { self.transform = transform }
    public typealias Body = Never
}
extension _TransactionModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        var transaction = _currentTransaction
        transform(&transaction)
        return withTransaction(transaction) { content(ctx) }
    }
}
extension View {
    public func transaction(_ transform: @escaping (inout Transaction) -> Void) -> some View {
        modifier(_TransactionModifier(transform: transform))
    }
}

extension Animation {
    public static var easeInOut: Animation { easeInOut(duration: 0.35) }
    public static var easeOut: Animation { easeOut(duration: 0.35) }
    public static func easeOut(duration: Double) -> Animation { Animation(box: AnimationBoxBase(duration: duration, curve: .easeOut)) }
    public static func spring(response: Double = 0.5, dampingFraction: Double = 0.825, blendDuration: Double = 0) -> Animation {
        Animation(box: AnimationBoxBase(duration: response))
    }
}

// MARK: - Effects built inline by clients

@frozen
public struct _BrightnessEffect: ViewModifier, Equatable {
    public var amount: Double
    @inlinable public init(amount: Double) { self.amount = amount }
    public typealias Body = Never
}
extension _BrightnessEffect: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        if amount != 0 { _unsupported("brightness(\(amount)) (the content is drawn with its own brightness)") }
        return content(ctx)
    }
}
extension View {
    @inlinable public func brightness(_ amount: Double) -> some View { modifier(_BrightnessEffect(amount: amount)) }
}

@frozen
public struct _GeometryGroupEffect: ViewModifier, Equatable {
    @inlinable public init() {}
    public typealias Body = Never
}
extension _GeometryGroupEffect: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] { content(ctx) }   // only matters for animated geometry
}

@frozen
public struct _MatchedGeometryEffect<ID: Hashable>: ViewModifier {
    public var id: ID
    public var namespace: Namespace.ID
    public var args: (properties: MatchedGeometryProperties, anchor: UnitPoint, isSource: Bool)
    @inlinable public init(id: ID, namespace: Namespace.ID, args: (properties: MatchedGeometryProperties, anchor: UnitPoint, isSource: Bool)) {
        self.id = id
        self.namespace = namespace
        self.args = args
    }
    public typealias Body = Never
}
extension _MatchedGeometryEffect: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        ctx.host.matchesGeometry = true
        let key = _MatchedKey(id: AnyHashable(id), namespace: namespace)
        return content(ctx).map { _MatchedElement($0, key: key, properties: args.properties, anchor: args.anchor, isSource: args.isSource) }
    }
}
internal struct _MatchedKey: Hashable { let id: AnyHashable; let namespace: Namespace.ID }

/// R565: a view that is no source gets the size and the place of the one with its id that is (the highlight behind the chosen part of a segmented
/// control). What the views around it are laid out by stays as it was.
internal final class _MatchedElement: _WrapperElement {
    let key: _MatchedKey, properties: MatchedGeometryProperties, anchor: UnitPoint, isSource: Bool
    init(_ child: _Element, key: _MatchedKey, properties: MatchedGeometryProperties, anchor: UnitPoint, isSource: Bool) {
        self.key = key; self.properties = properties; self.anchor = anchor; self.isSource = isSource
        super.init(child)
    }
    fileprivate func follow(_ source: CGRect, from origin: CGPoint) {
        let size = child.sizeThatFits(_Proposal(properties.contains(.size) ? source.size : frame.size))
        // (the two views' anchors lie on each other; without the position, the anchor stays where it was)
        let target = properties.contains(.position) ? _rect(source.origin.x - origin.x, source.origin.y - origin.y, source.size.width, source.size.height)
                                                    : _rect(0, 0, frame.size.width, frame.size.height)
        child.place(in: _rect(target.origin.x + (target.size.width - size.width) * anchor.x, target.origin.y + (target.size.height - size.height) * anchor.y,
                              size.width, size.height))
    }
}
extension _Host {
    /// After the layout of the whole tree, when every source has its place.
    func matchGeometry() {
        guard matchesGeometry, let root = root else { return }
        var sources: [_MatchedKey: CGRect] = [:], followers: [(_MatchedElement, CGPoint)] = []
        func visit(_ element: _Element, _ origin: CGPoint) {
            if let matched = element as? _MatchedElement {
                if !matched.isSource { followers.append((matched, origin)) }
                else if sources[matched.key] == nil { sources[matched.key] = CGRect(origin: origin, size: matched.frame.size) }
            }
            for child in element.children { visit(child, CGPoint(x: origin.x + child.frame.origin.x, y: origin.y + child.frame.origin.y)) }
        }
        visit(root, root.frame.origin)
        for (follower, origin) in followers { if let source = sources[follower.key] { follower.follow(source, from: origin) } }
    }
}

public struct ContentShapeKinds: OptionSet, Sendable {
    public var rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let interaction = ContentShapeKinds(rawValue: 1 << 0)
    public static let dragPreview = ContentShapeKinds(rawValue: 1 << 1)
    public static let contextMenuPreview = ContentShapeKinds(rawValue: 1 << 2)
    public static let hoverEffect = ContentShapeKinds(rawValue: 1 << 3)
    public static let focusEffect = ContentShapeKinds(rawValue: 1 << 4)
    public static let accessibility = ContentShapeKinds(rawValue: 1 << 5)
}
@frozen
public struct _ContentShapeKindModifier<ContentShape: Shape>: ViewModifier {
    public var shape: ContentShape
    public var eoFill: Bool
    public var kind: ContentShapeKinds
    @inlinable public init(shape: ContentShape, eoFill: Bool = false, kind: ContentShapeKinds) {
        self.shape = shape
        self.eoFill = eoFill
        self.kind = kind
    }
    public typealias Body = Never
}
extension _ContentShapeKindModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        // The interaction shape is the hit-testing shape; the other kinds describe previews and focus rings.
        guard kind.contains(.interaction) else { return content(ctx) }
        return _resolveModifier(_ContentShapeModifier(shape: shape, eoFill: eoFill), content: content, ctx)
    }
}
extension View {
    public func contentShape<S: Shape>(_ kind: ContentShapeKinds, _ shape: S, eoFill: Bool = false) -> some View {
        modifier(_ContentShapeKindModifier(shape: shape, eoFill: eoFill, kind: kind))
    }
}

// MARK: - Shapes

public protocol RectangularShape: Shape {}
public protocol RoundedRectangularShape: RectangularShape, InsettableShape {
    /// R526: the corner radii of the shape in a rectangle of the given size (nil: not known without a size).
    func corners(in size: CGSize?) -> RoundedRectangularShapeCorners?
}
extension RoundedRectangle: RoundedRectangularShape {}
extension Capsule: RoundedRectangularShape {}

public struct _ContainerRoundedRectangularShapeModifier<S: RoundedRectangularShape>: ViewModifier {
    internal var shape: S
    public init(shape: S) { self.shape = shape }
    public typealias Body = Never
}
extension _ContainerRoundedRectangularShapeModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] { content(ctx) }   // no concentric container shapes here
}

@frozen
public struct _SizedShape<S: Shape>: Shape {
    public var shape: S
    public var size: CGSize
    @inlinable public init(shape: S, size: CGSize) {
        self.shape = shape
        self.size = size
    }
    public func path(in rect: CGRect) -> Path { shape.path(in: CGRect(origin: rect.origin, size: size)) }
    public func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize { size }
    public typealias AnimatableData = EmptyAnimatableData
    public typealias Body = _ShapeView<_SizedShape<S>, ForegroundStyle>
}

/// Stored as Apple stores it (top-left, top-right, bottom-right, bottom-left; clients build it inline); the
/// leading/trailing names are the left-to-right views of those corners.
@frozen
public struct RectangleCornerRadii: Equatable, Sendable {
    @usableFromInline internal var topLeft: CGFloat
    @usableFromInline internal var topRight: CGFloat
    @usableFromInline internal var bottomRight: CGFloat
    @usableFromInline internal var bottomLeft: CGFloat
    @usableFromInline internal init(topLeft: CGFloat, topRight: CGFloat, bottomRight: CGFloat, bottomLeft: CGFloat) {
        self.topLeft = topLeft; self.topRight = topRight; self.bottomRight = bottomRight; self.bottomLeft = bottomLeft
    }
    public init(topLeading: CGFloat = 0, bottomLeading: CGFloat = 0, bottomTrailing: CGFloat = 0, topTrailing: CGFloat = 0) {
        self.init(topLeft: topLeading, topRight: topTrailing, bottomRight: bottomTrailing, bottomLeft: bottomLeading)
    }
    public var topLeading: CGFloat { get { topLeft } set { topLeft = newValue } }
    public var bottomLeading: CGFloat { get { bottomLeft } set { bottomLeft = newValue } }
    public var bottomTrailing: CGFloat { get { bottomRight } set { bottomRight = newValue } }
    public var topTrailing: CGFloat { get { topRight } set { topRight = newValue } }
}
@frozen
public struct UnevenRoundedRectangle: Shape {
    public var cornerRadii: RectangleCornerRadii
    public var style: RoundedCornerStyle
    @inlinable public init(cornerRadii: RectangleCornerRadii, style: RoundedCornerStyle = .circular) {
        self.cornerRadii = cornerRadii
        self.style = style
    }
    public init(topLeadingRadius: CGFloat = 0, bottomLeadingRadius: CGFloat = 0, bottomTrailingRadius: CGFloat = 0,
                topTrailingRadius: CGFloat = 0, style: RoundedCornerStyle = .circular) {
        self.init(cornerRadii: RectangleCornerRadii(topLeading: topLeadingRadius, bottomLeading: bottomLeadingRadius,
                                                    bottomTrailing: bottomTrailingRadius, topTrailing: topTrailingRadius), style: style)
    }
    public func path(in rect: CGRect) -> Path { _unevenRoundedPath(rect, cornerRadii) }
    public typealias AnimatableData = EmptyAnimatableData
    public typealias Body = _ShapeView<UnevenRoundedRectangle, ForegroundStyle>

    @usableFromInline
    @frozen
    internal struct _Inset: InsettableShape {
        @usableFromInline internal var base: UnevenRoundedRectangle
        @usableFromInline internal var amount: CGFloat
        @inlinable internal init(base: UnevenRoundedRectangle, amount: CGFloat) {
            self.base = base
            self.amount = amount
        }
        @usableFromInline internal func path(in rect: CGRect) -> Path {
            let r = base.cornerRadii
            let inner = RectangleCornerRadii(topLeading: max(0, r.topLeading - amount), bottomLeading: max(0, r.bottomLeading - amount),
                                             bottomTrailing: max(0, r.bottomTrailing - amount), topTrailing: max(0, r.topTrailing - amount))
            return _unevenRoundedPath(_rect(rect.origin.x + amount, rect.origin.y + amount, max(0, rect.size.width - 2 * amount), max(0, rect.size.height - 2 * amount)), inner)
        }
        @inlinable internal func inset(by amount: CGFloat) -> _Inset { _Inset(base: base, amount: self.amount + amount) }
        @usableFromInline internal typealias AnimatableData = EmptyAnimatableData
        @usableFromInline internal typealias Body = _ShapeView<_Inset, ForegroundStyle>
        @usableFromInline internal typealias InsetShape = _Inset
    }
}
extension UnevenRoundedRectangle: InsettableShape {
    @inlinable public func inset(by amount: CGFloat) -> some InsettableShape { _Inset(base: self, amount: amount) }
}
/// A rectangle whose corners are quarter circles of four different radii (cubic approximation; leading = left).
internal func _unevenRoundedPath(_ rect: CGRect, _ radii: RectangleCornerRadii) -> Path {
    let limit = min(rect.size.width, rect.size.height) / 2
    let tl = min(max(radii.topLeading, 0), limit), tr = min(max(radii.topTrailing, 0), limit)
    let bl = min(max(radii.bottomLeading, 0), limit), br = min(max(radii.bottomTrailing, 0), limit)
    let minX = rect.origin.x, minY = rect.origin.y, maxX = minX + rect.size.width, maxY = minY + rect.size.height
    let k: CGFloat = 0.5523
    var p = Path()
    p.move(to: CGPoint(x: minX + tl, y: minY))
    p.addLine(to: CGPoint(x: maxX - tr, y: minY))
    p.addCurve(to: CGPoint(x: maxX, y: minY + tr), control1: CGPoint(x: maxX - tr + tr * k, y: minY), control2: CGPoint(x: maxX, y: minY + tr - tr * k))
    p.addLine(to: CGPoint(x: maxX, y: maxY - br))
    p.addCurve(to: CGPoint(x: maxX - br, y: maxY), control1: CGPoint(x: maxX, y: maxY - br + br * k), control2: CGPoint(x: maxX - br + br * k, y: maxY))
    p.addLine(to: CGPoint(x: minX + bl, y: maxY))
    p.addCurve(to: CGPoint(x: minX, y: maxY - bl), control1: CGPoint(x: minX + bl - bl * k, y: maxY), control2: CGPoint(x: minX, y: maxY - bl + bl * k))
    p.addLine(to: CGPoint(x: minX, y: minY + tl))
    p.addCurve(to: CGPoint(x: minX + tl, y: minY), control1: CGPoint(x: minX, y: minY + tl - tl * k), control2: CGPoint(x: minX + tl - tl * k, y: minY))
    p.closeSubpath()
    return p
}

// MARK: - State scoped to a recognized pointer sequence

@propertyWrapper
@frozen
public struct GestureState<Value>: DynamicProperty {
    @usableFromInline internal var state: State<Value>
    @usableFromInline internal let reset: (Binding<Value>) -> Void

    public init(wrappedValue: Value) {
        self.init(wrappedValue: wrappedValue, resetTransaction: Transaction())
    }
    public init(initialValue: Value) { self.init(wrappedValue: initialValue) }
    public init(wrappedValue: Value, resetTransaction: Transaction) {
        state = State(wrappedValue: wrappedValue)
        reset = { binding in
            var write = binding
            write.transaction = resetTransaction
            write.wrappedValue = wrappedValue
        }
    }
    public init(initialValue: Value, resetTransaction: Transaction) {
        self.init(wrappedValue: initialValue, resetTransaction: resetTransaction)
    }
    public init(wrappedValue: Value, reset onReset: @escaping (Value, inout Transaction) -> Void) {
        state = State(wrappedValue: wrappedValue)
        reset = { binding in
            var write = binding
            var transaction = _currentTransaction
            onReset(binding.wrappedValue, &transaction)
            write.transaction = transaction
            write.wrappedValue = wrappedValue
        }
    }
    public init(initialValue: Value, reset: @escaping (Value, inout Transaction) -> Void) {
        self.init(wrappedValue: initialValue, reset: reset)
    }

    public var wrappedValue: Value { state.wrappedValue }
    public var projectedValue: GestureState<Value> { self }
}
extension GestureState where Value: ExpressibleByNilLiteral {
    public init(resetTransaction: Transaction = Transaction()) {
        self.init(wrappedValue: nil, resetTransaction: resetTransaction)
    }
    public init(reset: @escaping (Value, inout Transaction) -> Void) {
        self.init(wrappedValue: nil, reset: reset)
    }
}
extension GestureState: _InstallableProperty {
    static func _install(at pointer: UnsafeMutableRawPointer, _ ctx: _Context) {
        let field = pointer.assumingMemoryBound(to: GestureState<Value>.self)
        withUnsafeMutablePointer(to: &field.pointee.state) {
            State<Value>._install(at: UnsafeMutableRawPointer($0), ctx)
        }
    }
}

@frozen
public struct GestureStateGesture<Base: Gesture, State>: Gesture {
    public typealias Value = Base.Value
    public var base: Base
    public var state: GestureState<State>
    public var body: (GestureStateGesture<Base, State>.Value, inout State, inout Transaction) -> Void
    @inlinable public init(base: Base, state: GestureState<State>, body: @escaping (GestureStateGesture<Base, State>.Value, inout State, inout Transaction) -> Void) {
        self.base = base
        self.state = state
        self.body = body
    }
    public typealias Body = Never
}
extension GestureStateGesture: _ChoiceSource {
    func _choices(_ ctx: _Context, depth: Int) -> [_GestureChoice]? {
        let transient = state
        let update = body
        return _pointerChoices(base, ctx, depth: depth)?.map { original in
            // Capture the installed location, never a snapshot of its value.
            // A host can resolve its body several times during a single drag.
            var result = original.observing({ (value: Base.Value) in
                var write = transient.state.projectedValue
                var next = write.wrappedValue
                var transaction = _currentTransaction
                update(value, &next, &transaction)
                write.transaction = transaction
                write.wrappedValue = next
            }, end: false)
            let previous = original.reset
            result.reset = {
                previous?()
                transient.reset(transient.state.projectedValue)
            }
            return result
        }
    }
}

extension Gesture {
    @inlinable public func updating<State>(_ state: GestureState<State>, body: @escaping (Value, inout State, inout Transaction) -> Void) -> GestureStateGesture<Self, State> {
        GestureStateGesture(base: self, state: state, body: body)
    }
}

public struct _ChangedGesture<Content: Gesture>: Gesture where Content.Value: Equatable {
    internal var content: Content
    internal var callback: (Content.Value) -> Void
    public typealias Value = Content.Value
    public typealias Body = Never
}
extension _ChangedGesture: _TapSource {
    func _tap() -> _TapRecognizer? { (content as? _TapSource)?._tap() }   // a tap has no intermediate values to report
}
extension Gesture where Value: Equatable {
    public func onChanged(_ action: @escaping (Value) -> Void) -> _ChangedGesture<Self> { _ChangedGesture(content: self, callback: action) }
}
extension Optional: Gesture where Wrapped: Gesture {
    public typealias Value = Wrapped.Value
    public typealias Body = Never
}

public struct DragGesture: Gesture {
    public struct Value: Equatable, Sendable {
        public var time: Date
        public var location: CGPoint
        public var startLocation: CGPoint
        public var translation: CGSize { CGSize(width: location.x - startLocation.x, height: location.y - startLocation.y) }
        internal var sampledVelocity: CGSize
        public var velocity: CGSize { sampledVelocity }

        // Project the release as exponential deceleration. The retention is
        // a model parameter per millisecond, independent of display cadence.
        // Sum the remaining geometric series of displacements in points.
        public var predictedEndLocation: CGPoint {
            let retention: CGFloat = 0.998
            let coast = retention / (1000 * (1 - retention))
            return CGPoint(x: location.x + velocity.width * coast,
                           y: location.y + velocity.height * coast)
        }
        public var predictedEndTranslation: CGSize {
            let end = predictedEndLocation
            return CGSize(width: end.x - startLocation.x, height: end.y - startLocation.y)
        }
    }
    public var minimumDistance: CGFloat
    public var coordinateSpace: CoordinateSpace
    public init(minimumDistance: CGFloat = 10, coordinateSpace: CoordinateSpace = .local) {
        self.minimumDistance = minimumDistance
        self.coordinateSpace = coordinateSpace
    }
    public init<C: CoordinateSpaceProtocol>(minimumDistance: CGFloat = 10, coordinateSpace: C) {
        self.minimumDistance = minimumDistance
        self.coordinateSpace = coordinateSpace.coordinateSpace
    }
    public typealias Body = Never
}

// MARK: - Containers

public struct HSplitView<Content: View>: View {
    internal var content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }
    /// The panes side by side with a hairline between them (the dividers cannot be dragged).
    public var body: some View { HStack(alignment: .center, spacing: 1) { content } }
}
public struct VSplitView<Content: View>: View {
    internal var content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }
    public var body: some View { VStack(alignment: .center, spacing: 1) { content } }
}

public struct Section<Parent, Content, Footer> {
    internal var header: Parent
    internal var content: Content
    internal var footer: Footer
    internal var isExpanded: Binding<Bool>?
    @usableFromInline
    internal static func create(isExpanded: Binding<Bool>?, content: Content, header: Parent, footer: Footer) -> Section<Parent, Content, Footer> {
        Section(header: header, content: content, footer: footer, isExpanded: isExpanded)
    }
}
extension Section: View where Parent: View, Content: View, Footer: View {
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
    public init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Parent, @ViewBuilder footer: () -> Footer) {
        self.init(header: header(), content: content(), footer: footer(), isExpanded: nil)
    }
}
extension Section: _PrimitiveView where Parent: View, Content: View, Footer: View {
    /// Header, rows and footer as consecutive elements of the enclosing container (a list shows them as rows).
    func _resolve(_ ctx: _Context) -> [_Element] {
        if ctx.env[_FormKindKey.self] == .grouped {
            // R526: a Section of a grouped Form (R526Controls.swift): header and footer in secondary text, rows boxed.
            var inner = ctx
            inner.env[_FormKindKey.self] = nil
            var captions = inner
            if captions.env._foregroundColor == nil { captions.env._foregroundColor = .secondary }
            let header = _resolveView(self.header, captions.child(0))
            let rows = isExpanded?.wrappedValue ?? true ? _resolveView(content, inner.child(1)) : []
            let footer = _resolveView(self.footer, captions.child(2))
            return [_groupedSection(header: header, rows: rows, footer: footer, host: ctx.host)]
        }
        var elements = _resolveView(header, ctx.child(0))
        if isExpanded?.wrappedValue ?? true { elements += _resolveView(content, ctx.child(1)) }
        elements += _resolveView(footer, ctx.child(2))
        return ctx.env[_InMenuKey.self] ? [_MenuSectionEdge()] + elements + [_MenuSectionEdge()] : elements
    }
}
extension Section where Parent: View, Content: View, Footer == EmptyView {
    public init(header: Parent, @ViewBuilder content: () -> Content) {
        self.init(header: header, content: content(), footer: EmptyView(), isExpanded: nil)
    }
    public init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Parent) {
        self.init(header: header(), content: content(), footer: EmptyView(), isExpanded: nil)
    }
}
extension Section where Parent == EmptyView, Content: View, Footer == EmptyView {
    public init(@ViewBuilder content: () -> Content) {
        self.init(header: EmptyView(), content: content(), footer: EmptyView(), isExpanded: nil)
    }
}
extension Section where Parent == Text, Content: View, Footer == EmptyView {
    public init<S: StringProtocol>(_ title: S, @ViewBuilder content: () -> Content) {
        self.init(header: Text(title), content: content(), footer: EmptyView(), isExpanded: nil)
    }
}

extension ForEach {
    @usableFromInline
    internal static func create(_ data: Data, id: KeyPath<Data.Element, ID>, content: @escaping (Data.Element) -> Content) -> ForEach<Data, ID, Content> {
        ForEach(data: data, content: content, id: { $0[keyPath: id] })
    }
    /// For LogicBridge's Charts, whose content is no view.
    public static func _make(_ data: Data, id: KeyPath<Data.Element, ID>, content: @escaping (Data.Element) -> Content) -> ForEach<Data, ID, Content> { ForEach(data: data, content: content, id: { $0[keyPath: id] }) }
}
extension ForEach where ID == Data.Element.ID, Data.Element: Identifiable {
    @usableFromInline
    internal static func create(_ data: Data, content: @escaping (Data.Element) -> Content) -> ForEach<Data, ID, Content> {
        ForEach(data: data, content: content, id: { $0.id })
    }
}
extension ForEach where Data == Range<Int>, ID == Int {
    @usableFromInline
    internal static func create(_ data: Range<Int>, content: @escaping (Int) -> Content) -> ForEach<Data, ID, Content> {
        ForEach(data: data, content: content, id: { $0 })
    }
}

private struct _GridSpacingKey: EnvironmentKey {
    static var defaultValue: CGFloat? { nil }
}
public struct GridLayout {
    public var alignment: Alignment
    public var horizontalSpacing: CGFloat?
    public var verticalSpacing: CGFloat?
    public init(alignment: Alignment = .center, horizontalSpacing: CGFloat? = nil, verticalSpacing: CGFloat? = nil) {
        self.alignment = alignment
        self.horizontalSpacing = horizontalSpacing
        self.verticalSpacing = verticalSpacing
    }
}
/// R526: a real grid (R526Layout.swift, _GridLayoutElement): columns sized across rows, spanning and unsized cells,
/// column alignments. The stored layouts of Grid and GridRow are Apple's (`_VariadicView.Tree<GridLayout, Content>` and
/// `_VariadicView.Tree<_GridRowLayout, Content>`): Logic builds both inline.
public struct Grid<Content: View>: View {
    internal var layout: GridLayout
    internal var content: Content
    public init(alignment: Alignment = .center, horizontalSpacing: CGFloat? = nil, verticalSpacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        layout = GridLayout(alignment: alignment, horizontalSpacing: horizontalSpacing, verticalSpacing: verticalSpacing)
        self.content = content()
    }
    public var body: some View { _GridResolver(layout: layout, content: content) }
}
extension Grid: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { _GridResolver(layout: layout, content: content)._resolve(ctx) }
}
internal struct _GridResolver<Content: View>: View, _PrimitiveView {
    let layout: GridLayout
    let content: Content
    typealias Body = Never
    var body: Never { _primitiveBody(Self.self) }
    func _resolve(_ ctx: _Context) -> [_Element] {
        var inner = ctx.child(0)
        inner.stackAxis = .vertical
        inner.env._gridHorizontalSpacing = layout.horizontalSpacing
        let rows = _resolveView(content, inner)
        return [_GridLayoutElement(rows: rows, alignment: layout.alignment, hSpacing: layout.horizontalSpacing, vSpacing: layout.verticalSpacing)]
    }
}
public struct GridRow<Content: View>: View {
    internal var alignment: VerticalAlignment?
    internal var content: Content
    public init(alignment: VerticalAlignment? = nil, @ViewBuilder content: () -> Content) {
        self.alignment = alignment
        self.content = content()
    }
    public var body: some View { _GridRowResolver(alignment: alignment, content: content) }
}
extension GridRow: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { _GridRowResolver(alignment: alignment, content: content)._resolve(ctx) }
}
internal struct _GridRowResolver<Content: View>: View, _PrimitiveView {
    let alignment: VerticalAlignment?
    let content: Content
    typealias Body = Never
    var body: Never { _primitiveBody(Self.self) }
    func _resolve(_ ctx: _Context) -> [_Element] {
        var inner = ctx.child(0)
        inner.stackAxis = .horizontal
        let cells = _resolveView(content, inner)
        return [_GridRowElement(cells: cells, alignment: alignment, spacing: ctx.env._gridHorizontalSpacing)]
    }
}
extension EnvironmentValues {
    internal var _gridHorizontalSpacing: CGFloat? {
        get { self[_GridSpacingKey.self] }
        set { self[_GridSpacingKey.self] = newValue }
    }
}

internal struct _SliderLabels {
    let label: _LabelSource
    let minimum: _LabelSource?
    let maximum: _LabelSource?
}
/// The track between its value labels, the title leading (hidden by labelsHidden()).
internal struct _SliderWithLabels<Track: View>: View, _PrimitiveView {
    let labels: _SliderLabels?
    let track: Track
    typealias Body = Never
    var body: Never { _primitiveBody(Self.self) }
    func _resolve(_ ctx: _Context) -> [_Element] {
        let trackElements = _resolveView(track, ctx.child(0))
        guard let labels = labels else { return trackElements }
        var row: [_Element] = []
        if let minimum = labels.minimum { row += minimum.resolve(ctx.child(1)) }
        row.append(_single(trackElements))
        if let maximum = labels.maximum { row += maximum.resolve(ctx.child(2)) }
        let control: _Element = row.count == 1 ? row[0] : _StackElement(children: row, axis: .horizontal, spacing: 6, crossAlignment: 0.5)
        if ctx.env[_LabelsHiddenKey.self] { return [control] }
        let title = labels.label.resolve(ctx.child(3))
        if title.isEmpty { return [control] }
        return [_StackElement(children: [_single(title), control], axis: .horizontal, spacing: 8, crossAlignment: 0.5)]
    }
}

/// A bound slider with a continuous editing session.
public struct Slider<Label: View, ValueLabel: View>: View {
    internal var fraction: () -> Double
    internal var edit: (Bool) -> Void
    internal var update: (Double) -> Void
    /// R526: the title and minimum/maximum value labels (R526Controls.swift initialisers).
    internal var labels: _SliderLabels? = nil
    public var body: some View { _SliderWithLabels(labels: labels, track: _track) }
    internal var _track: some View {
        let fraction = min(max(self.fraction(), 0), 1)
        let edit = self.edit, update = self.update
        return GeometryReader { proxy in
            var editing = false
            return ZStack(alignment: .leading) {
                Capsule().fill(Color.gray.opacity(0.35)).frame(height: 4)
                Capsule().fill(Color.accentColor).frame(width: max(4, proxy.size.width * CGFloat(fraction)), height: 4)
                Circle().fill(Color.white).frame(width: 14, height: 14).offset(x: (proxy.size.width - 14) * CGFloat(fraction))
            }
            .frame(width: proxy.size.width, height: 16)
            .gesture(DragGesture(minimumDistance: 0).onChanged { sample in
                if !editing { editing = true; edit(true) }
                update(Double(min(1, max(0, (sample.location.x - 7) / max(1, proxy.size.width - 14)))))
            }.onEnded { _ in editing = false; edit(false) })
        }
        .frame(height: 16)
    }
}
extension Slider where Label == EmptyView, ValueLabel == EmptyView {
    public init<V: BinaryFloatingPoint>(value: Binding<V>, in bounds: ClosedRange<V> = 0...1,
                                        onEditingChanged: @escaping (Bool) -> Void = { _ in }) where V.Stride: BinaryFloatingPoint {
        edit = onEditingChanged
        update = { fraction in
            let next = bounds.lowerBound + V(fraction) * (bounds.upperBound - bounds.lowerBound)
            if value.wrappedValue != next { value.wrappedValue = next }
        }
        fraction = {
            let span = bounds.upperBound - bounds.lowerBound
            return span > 0 ? Double((value.wrappedValue - bounds.lowerBound) / span) : 0
        }
    }
}

// MARK: - Environment values

public struct ContentTransition: Equatable, Sendable {
    internal var raw: Int
    public static let identity = ContentTransition(raw: 0)
    public static let interpolate = ContentTransition(raw: 1)
    public static let opacity = ContentTransition(raw: 2)
}
private struct _ContentTransitionKey: EnvironmentKey {
    static var defaultValue: ContentTransition { .identity }
}
private struct _DefaultMinListRowHeightKey: EnvironmentKey {
    static var defaultValue: CGFloat { 24 }
}
extension EnvironmentValues {
    public var contentTransition: ContentTransition {
        get { self[_ContentTransitionKey.self] }
        set { self[_ContentTransitionKey.self] = newValue }
    }
    public var defaultMinListRowHeight: CGFloat {
        get { self[_DefaultMinListRowHeightKey.self] }
        set { self[_DefaultMinListRowHeightKey.self] = newValue }
    }
}

// MARK: - Timeline

public struct AnimationTimelineSchedule: TimelineSchedule {
    internal var minimumInterval: Double
    internal var paused: Bool
    public struct Entries: Sequence, IteratorProtocol {
        internal var upcoming: Date?
        internal let interval: Double
        public mutating func next() -> Date? {
            guard let current = upcoming else { return nil }
            upcoming = interval > 0 ? current.addingTimeInterval(interval) : nil
            return current
        }
    }
    /// One entry per display frame (1/60 s when no minimum interval is given); a paused schedule has one entry.
    public init(minimumInterval: Double? = nil, paused: Bool = false) {
        self.minimumInterval = max(minimumInterval ?? 1.0 / 60.0, 1.0 / 120.0)
        self.paused = paused
    }
    public func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries {
        Entries(upcoming: startDate, interval: paused ? 0 : minimumInterval)
    }
}

// MARK: - Tasks and geometry actions

@available(macOS 15.0, *)
public struct _TaskModifier2: ViewModifier {
    internal var priority: TaskPriority
    internal var action: @isolated(any) () async -> Void
    /// `name` labels the task for debuggers and `executorPreference` is a scheduling hint; neither changes what runs.
    public init(name: String, executorPreference: (any TaskExecutor)?, priority: TaskPriority, action: __owned @escaping @isolated(any) () async -> Void) {
        self.priority = priority
        self.action = action
    }
    public typealias Body = Never
}
@available(macOS 15.0, *)
extension _TaskModifier2: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let priority = self.priority, action = self.action
        let _: _TaskSlot = ctx.host.slot(ctx.path.appending(-4202)) {
            let slot = _TaskSlot()
            slot.task = Task(priority: priority) { await action() }
            return slot
        }
        return content(ctx)
    }
}
@available(macOS 15.0, *)
public struct _TaskValueModifier2<Value: Equatable>: ViewModifier {
    internal var value: Value
    internal var priority: TaskPriority
    internal var action: @isolated(any) () async -> Void
    public init(id: Value, name: String, executorPreference: (any TaskExecutor)?, priority: TaskPriority, action: __owned @escaping @isolated(any) () async -> Void) {
        self.value = id
        self.priority = priority
        self.action = action
    }
    public typealias Body = Never
}
@available(macOS 15.0, *)
extension _TaskValueModifier2: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let priority = self.priority, action = self.action
        let slot: _TaskValueSlot<Value> = ctx.host.slot(ctx.path.appending(-4203)) { _TaskValueSlot<Value>() }
        if slot.value != value {
            slot.task?.cancel()
            slot.value = value
            slot.task = Task(priority: priority) { await action() }
        }
        return content(ctx)
    }
}

/// @frozen as in Apple's SDK: clients receive it from the initializer in registers (two closures, 32 bytes).
@frozen
public struct _GeometryActionModifier<Value: Equatable>: ViewModifier {
    public var value: (GeometryProxy) -> Value
    public var action: (Value) -> Void
    @inlinable public init(value: @escaping (GeometryProxy) -> Value, action: @escaping (Value) -> Void) {
        self.value = value
        self.action = action
    }
    public typealias Body = Never
}
extension _GeometryActionModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        _MeasureModifier(transform: value, action: { _, next in action(next) })._resolve(content: content, ctx)
    }
}

// MARK: - AttributedString

extension Color: @unchecked Sendable {}
extension AttributeScopes {
    public var swiftUI: SwiftUIAttributes.Type { SwiftUIAttributes.self }
    public struct SwiftUIAttributes: AttributeScope {
        public let foregroundColor: ForegroundColorAttribute
        public let backgroundColor: BackgroundColorAttribute
        /// R526: the font attribute (FontAttribute is declared in R526Controls.swift).
        public let font: FontAttribute
        public let foundation: AttributeScopes.FoundationAttributes
        public enum ForegroundColorAttribute: AttributedStringKey {
            public typealias Value = Color
            public static let name = "SwiftUI.ForegroundColor"
        }
        public enum BackgroundColorAttribute: AttributedStringKey {
            public typealias Value = Color
            public static let name = "SwiftUI.BackgroundColor"
        }
    }
}
extension AttributeDynamicLookup {
    public subscript<T: AttributedStringKey>(dynamicMember keyPath: KeyPath<AttributeScopes.SwiftUIAttributes, T>) -> T { self[T.self] }
}
extension Text {
    /// The characters of the attributed string in the text's own style (per-run attributes are not applied yet).
    public init(_ attributedContent: AttributedString) { self.init(String(attributedContent.characters)) }
}

// Subtract a contained, clockwise contour using the nonzero winding rule.
// Keep the original cubic curves rather than flattening the rounded corners.
@frozen
public struct _ShapeSubtraction<Base: Shape, Cut: Shape>: Shape {
    public var base: Base
    public var cut: Cut
    public var eoFill: Bool
    public init(_ base: Base, _ cut: Cut, eoFill: Bool = false) {
        self.base = base
        self.cut = cut
        self.eoFill = eoFill
    }
    public typealias AnimatableData = EmptyAnimatableData
    public typealias Body = _ShapeView<Self, ForegroundStyle>
    public func path(in rect: CGRect) -> Path {
        var result = base.path(in: rect)
        guard base is Rectangle, cut is UnevenRoundedRectangle || cut is Rectangle else {
            _unsupported("shape subtraction with intersecting or arbitrary contours")
            return Path()
        }
        let inner = cut.path(in: rect)
        if result == inner { return Path() }
        var previous = rect.origin
        var segments: [(CGPoint, Path.Element)] = []
        for element in inner._elements() {
            switch element {
            case .move(let p): previous = p
            case .line(let p), .quadCurve(let p, _), .curve(let p, _, _):
                segments.append((previous, element))
                previous = p
            case .closeSubpath: break
            }
        }
        result.move(to: previous)
        for (start, element) in segments.reversed() {
            switch element {
            case .line: result.addLine(to: start)
            case .quadCurve(_, let c): result.addQuadCurve(to: start, control: c)
            case .curve(_, let a, let b): result.addCurve(to: start, control1: b, control2: a)
            default: break
            }
        }
        result.closeSubpath()
        return result
    }
}
