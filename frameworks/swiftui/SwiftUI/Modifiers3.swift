// LogicBridge SwiftUI: the `extension View` modifiers Logic Pro 12 calls by symbol (signatures as in Apple's interface;
// see reports/demangle-full.txt). Modifiers this module draws or lays out are implemented; the others keep the view
// unchanged and say so once on stderr ("SwiftUI (LogicBridge): not implemented: ...") - nothing is pretended.
import Foundation
import CoreGraphics
import AppKit
import Combine

// MARK: - Geometry effects

/// Draws (and hit-tests) its child through an affine transform around an anchor; layout is not affected.
internal final class _TransformElement: _WrapperElement {
    let scale: CGSize
    let radians: CGFloat
    let anchor: UnitPoint
    init(_ child: _Element, scale: CGSize, radians: CGFloat, anchor: UnitPoint) {
        self.scale = scale; self.radians = radians; self.anchor = anchor
        super.init(child)
    }
    override func paintsLike(_ other: _Element) -> Bool {
        guard let o = other as? _TransformElement else { return false }
        return o.scale.width == scale.width && o.scale.height == scale.height && o.radians == radians && o.anchor == anchor
    }
    override func ink(_ below: CGRect) -> CGRect { scale.width == 0 || scale.height == 0 ? _noInk : _wider(innerMap.box(below), 1) }
    override var innerMap: _Map {
        let p = pivot, c = CGFloat(cos(Double(radians))), s = CGFloat(sin(Double(radians)))
        let m = _Map(a: c * scale.width, b: s * scale.width, c: -s * scale.height, d: c * scale.height, x: p.x, y: p.y)
        return m.moved(CGPoint(x: -p.x, y: -p.y))
    }
    private var pivot: CGPoint { CGPoint(x: frame.size.width * anchor.x, y: frame.size.height * anchor.y) }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        if scale.width == 0 || scale.height == 0 { return }
        let p = pivot
        NSGraphicsContext.saveGraphicsState()
        let transform = NSAffineTransform()
        transform.translateX(by: p.x, yBy: p.y)
        if radians != 0 { transform.rotate(byRadians: radians) }
        transform.scaleX(by: scale.width, yBy: scale.height)
        transform.translateX(by: -p.x, yBy: -p.y)
        transform.concat()
        super.draw(dc)
        NSGraphicsContext.restoreGraphicsState()
    }
    private func inverse(_ point: CGPoint) -> CGPoint? {
        if scale.width == 0 || scale.height == 0 { return nil }
        let p = pivot
        var x = point.x - p.x, y = point.y - p.y
        if radians != 0 {
            let c = CGFloat(cos(Double(-radians))), s = CGFloat(sin(Double(-radians)))
            (x, y) = (x * c - y * s, x * s + y * c)
        }
        return CGPoint(x: x / scale.width + p.x, y: y / scale.height + p.y)
    }
    override func hit(_ point: CGPoint) -> _InteractiveElement? {
        guard let local = inverse(point) else { return nil }
        return super.hit(local)
    }
}

@frozen
public struct _ScaleEffect: ViewModifier, Equatable {
    public var scale: CGSize
    public var anchor: UnitPoint
    @inlinable public init(scale: CGSize, anchor: UnitPoint = .center) { self.scale = scale; self.anchor = anchor }
    public typealias Body = Never
    public static func == (a: _ScaleEffect, b: _ScaleEffect) -> Bool { a.scale == b.scale && a.anchor == b.anchor }
}
extension _ScaleEffect: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        content(ctx).map { _TransformElement($0, scale: scale, radians: 0, anchor: anchor) }
    }
}

@frozen
public struct _RotationEffect: ViewModifier, Equatable {
    public var angle: Angle
    public var anchor: UnitPoint
    @inlinable public init(angle: Angle, anchor: UnitPoint = .center) { self.angle = angle; self.anchor = anchor }
    public typealias Body = Never
    public static func == (a: _RotationEffect, b: _RotationEffect) -> Bool { a.angle == b.angle && a.anchor == b.anchor }
}
extension _RotationEffect: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        content(ctx).map { _TransformElement($0, scale: CGSize(width: 1, height: 1), radians: CGFloat(angle.radians), anchor: anchor) }
    }
}

/// Takes the proposed size and centres its child on a point of it.
internal final class _PositionElement: _WrapperElement {
    let position: CGPoint
    init(_ child: _Element, _ position: CGPoint) { self.position = position; super.init(child) }
    override func sizeThatFits(_ proposal: _Proposal) -> CGSize {
        let own = child.sizeThatFits(proposal)
        return CGSize(width: proposal.width ?? own.width, height: proposal.height ?? own.height)
    }
    override func place(in rect: CGRect) {
        frame = rect
        let size = child.sizeThatFits(_Proposal(rect.size))
        child.place(in: _rect(position.x - size.width / 2, position.y - size.height / 2, size.width, size.height))
    }
}

@frozen
public struct _PositionLayout: ViewModifier {
    public var position: CGPoint
    @inlinable public init(position: CGPoint) { self.position = position }
    public typealias Body = Never
}
extension _PositionLayout: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        content(ctx).map { _PositionElement($0, position) }
    }
}

extension View {
    public func scaleEffect(x: CGFloat = 1.0, y: CGFloat = 1.0, anchor: UnitPoint = .center) -> some View {
        modifier(_ScaleEffect(scale: CGSize(width: x, height: y), anchor: anchor))
    }
    public func rotationEffect(_ angle: Angle, anchor: UnitPoint = .center) -> some View {
        modifier(_RotationEffect(angle: angle, anchor: anchor))
    }
    public func position(x: CGFloat = 0, y: CGFloat = 0) -> some View {
        modifier(_PositionLayout(position: CGPoint(x: x, y: y)))
    }
}

// MARK: - Hit testing, enabling

internal final class _NoHitElement: _WrapperElement {
    override func hit(_ point: CGPoint) -> _InteractiveElement? { nil }
}

@frozen
public struct _AllowsHitTestingModifier: ViewModifier, Equatable {
    public var allowsHitTesting: Bool
    @inlinable public init(allowsHitTesting: Bool) { self.allowsHitTesting = allowsHitTesting }
    public typealias Body = Never
}
extension _AllowsHitTestingModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        allowsHitTesting ? content(ctx) : content(ctx).map { _NoHitElement($0) }
    }
}

extension View {
    public func allowsHitTesting(_ enabled: Bool) -> some View { modifier(_AllowsHitTestingModifier(allowsHitTesting: enabled)) }
    public func disabled(_ disabled: Bool) -> some View {
        modifier(_EnvironmentKeyTransformModifier<Bool>(keyPath: \.isEnabled, transform: { $0 = $0 && !disabled }))
    }
}

// MARK: - Compositing (not drawn differently yet)

@frozen
public struct _BlendModeEffect: ViewModifier, Equatable {
    public var blendMode: BlendMode
    @inlinable public init(blendMode: BlendMode) { self.blendMode = blendMode }
    public typealias Body = Never
}
extension _BlendModeEffect: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        blendMode == .normal ? content(ctx) : content(ctx).map { _BlendElement($0, blendMode) }
    }
}

/// Everything below is put on what is there with the blend mode. (Each shape by itself; differs from Apple's only where shapes of one view overlap.)
internal final class _BlendElement: _WrapperElement {
    let mode: BlendMode
    init(_ child: _Element, _ mode: BlendMode) { self.mode = mode; super.init(child) }
    override func paintsLike(_ other: _Element) -> Bool { (other as? _BlendElement)?.mode == mode }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        guard let c = currentCanvasPort()?.takeUnretainedValue() else { super.draw(dc); return }
        c.saveGState(); defer { c.restoreGState() }
        _setBlendMode(c, _blendNumber(mode))
        super.draw(dc)
    }
}
@_silgen_name("CGContextSetBlendMode") internal func _setBlendMode(_ context: CGContext, _ mode: Int32)
/// CGBlendMode's numbers.
internal func _blendNumber(_ mode: BlendMode) -> Int32 {
    switch mode {
    case .normal: return 0
    case .multiply: return 1
    case .screen: return 2
    case .overlay: return 3
    case .darken: return 4
    case .lighten: return 5
    case .colorDodge: return 6
    case .colorBurn: return 7
    case .softLight: return 8
    case .hardLight: return 9
    case .difference: return 10
    case .exclusion: return 11
    case .hue: return 12
    case .saturation: return 13
    case .color: return 14
    case .luminosity: return 15
    case .sourceAtop: return 20
    case .destinationOver: return 21
    case .destinationOut: return 23
    case .plusDarker: return 26
    case .plusLighter: return 27
    }
}

@frozen
public struct _CompositingGroupEffect: ViewModifier, Equatable {
    @inlinable public init() {}
    public typealias Body = Never
}
extension _CompositingGroupEffect: _PrimitiveModifier {
    // Children are drawn directly instead of through an offscreen layer; this differs only when a group opacity or
    // blend mode is applied to overlapping children.
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] { content(ctx) }
}

@frozen
public struct _BlurEffect: ViewModifier, Equatable {
    public var radius: CGFloat
    public var isOpaque: Bool
    @inlinable public init(radius: CGFloat, opaque: Bool) { self.radius = radius; isOpaque = opaque }
    public typealias Body = Never
}
extension _BlurEffect: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        guard radius > 0, radius.isFinite else { return content(ctx) }
        return content(ctx).map { _BlurredElement($0, radius: radius) }
    }
}

@_silgen_name("LBBlurBegin")
private func _blurBegin(_ width: Double, _ height: Double, _ radius: Double) -> UnsafeMutableRawPointer?
@_silgen_name("LBBlurEnd")
private func _blurEnd(_ state: UnsafeMutableRawPointer)

/// R562: the view drawn on a surface of its own and softened (a Gaussian; the radius is its standard deviation), for the glow behind Logic's Studio instruments.
private final class _BlurredElement: _WrapperElement {
    let radius: CGFloat
    init(_ child: _Element, radius: CGFloat) {
        self.radius = radius
        super.init(child)
        self.traits = child.traits
    }
    override func paintsLike(_ other: _Element) -> Bool { (other as? _BlurredElement)?.radius == radius }
    override var reach: CGFloat { 3 * radius + 2 }
    override func ink(_ below: CGRect) -> CGRect { below.size.width > 0 ? _wider(below, reach) : _noInk }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        let size = frame.size, room = reach
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        func move(_ by: CGFloat) { currentCanvasPort().map { CGContextTranslateCTM($0.takeUnretainedValue(), by, by) } }
        move(-room)
        // (nil: nothing of it is to be drawn now)
        guard let state = _blurBegin(Double(size.width + 2 * room), Double(size.height + 2 * room), Double(radius)) else { return }
        move(room)
        dc.draw(child)
        _blurEnd(state)
    }
}

// A shader over the view's picture (R565).
internal struct _ColorEffect: ViewModifier {
    var shader: Shader?
    typealias Body = Never
}
extension _ColorEffect: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        guard let shader else { return content(ctx) }
        return content(ctx).map { _ShadedElement($0, shader: shader, environment: ctx.env) }
    }
}

@_silgen_name("LBShaderBegin")
private func _shaderBegin(_ width: Double, _ height: Double) -> UnsafeMutableRawPointer?
@_silgen_name("LBShaderEnd")
private func _shaderEnd(_ state: UnsafeMutableRawPointer, _ library: UnsafePointer<CChar>, _ name: UnsafePointer<CChar>, _ arguments: UnsafePointer<Float>, _ count: Int)

private final class _ShadedElement: _WrapperElement {
    let shader: Shader
    let environment: EnvironmentValues
    init(_ child: _Element, shader: Shader, environment: EnvironmentValues) {
        self.shader = shader; self.environment = environment
        super.init(child)
        self.traits = child.traits
    }
    override func paintsLike(_ other: _Element) -> Bool { (other as? _ShadedElement)?.shader == shader }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        let size = frame.size
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return }
        guard let state = _shaderBegin(Double(size.width), Double(size.height)) else { dc.draw(child); return }
        dc.draw(child)
        let bundle = shader.library.flatMap { Bundle(path: $0) } ?? Bundle.main
        let numbers: [Float] = shader.arguments.flatMap { $0.numbers(size, environment) } + [0]
        _shaderEnd(state, bundle.path(forResource: "default", ofType: "metallib") ?? "", shader.name, numbers, numbers.count - 1)
    }
}

// An aligned mask contributes alpha only. It never becomes a hit target
// or a native AppKit sibling. Layout and interaction remain the child's.
@_silgen_name("LBMaskBegin")
private func _maskBegin(_ width: Double, _ height: Double) -> UnsafeMutableRawPointer?
@_silgen_name("LBMaskContent")
private func _maskContent(_ state: UnsafeMutableRawPointer)
@_silgen_name("LBMaskEnd")
private func _maskEnd(_ state: UnsafeMutableRawPointer)

private final class _MaskedElement: _WrapperElement {
    let mask: _Element
    let alignment: Alignment
    init(_ child: _Element, mask: _Element, alignment: Alignment) {
        self.mask = mask
        self.alignment = alignment
        super.init(child)
        // The mask is not among the children: a masked view is always drawn again.
        self.layoutPriority = child.layoutPriority
        self.traits = child.traits
    }
    override func place(in rect: CGRect) {
        super.place(in: rect)
        mask.place(in: alignment._place(mask.sizeThatFits(_Proposal(rect.size)), in: rect.size))
    }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        let size = frame.size
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return }
        // R562: room around the view: strokes reach beyond it (the arcs around Logic's knobs were cut flat at the top and the left).
        let room: CGFloat = 8
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        func move(_ by: CGFloat) { currentCanvasPort().map { CGContextTranslateCTM($0.takeUnretainedValue(), by, by) } }
        move(-room)
        guard let state = _maskBegin(Double(size.width + 2 * room), Double(size.height + 2 * room)) else { return }   // (nothing of it is to be drawn now)
        // Inherited opacity belongs to the content and must not attenuate
        // the independently resolved alpha a second time.
        move(room)
        _DrawContext().draw(mask)
        _maskContent(state)
        move(room)
        dc.draw(child)
        _maskEnd(state)
    }
}

private func _masked<Mask: View>(_ mask: Mask, alignment: Alignment,
    content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
    content(ctx).enumerated().map { index, child in
        var inner = ctx.child(1).child(index)
        inner.stackAxis = nil
        return _MaskedElement(child, mask: _single(_resolveView(mask, inner)), alignment: alignment)
    }
}

@frozen
public struct _MaskEffect<Mask: View>: ViewModifier {
    public var mask: Mask
    @inlinable public init(mask: Mask) { self.mask = mask }
    public typealias Body = Never
}
extension _MaskEffect: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        _masked(mask, alignment: .center, content: content, ctx)
    }
}

@frozen
public struct _MaskAlignmentEffect<Mask: View>: ViewModifier {
    public var alignment: Alignment
    public var mask: Mask
    @inlinable public init(alignment: Alignment, mask: Mask) { self.alignment = alignment; self.mask = mask }
    public typealias Body = Never
}
extension _MaskAlignmentEffect: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        _masked(mask, alignment: alignment, content: content, ctx)
    }
}

extension View {
    @inlinable public func mask<Mask: View>(_ mask: Mask) -> some View {
        modifier(_MaskEffect(mask: mask))
    }
}

@frozen
public struct _OverlayStyleModifier<Style: ShapeStyle>: ViewModifier {
    public var style: Style
    public var ignoresSafeAreaEdges: Edge.Set
    @inlinable public init(style: Style, ignoresSafeAreaEdges: Edge.Set) { self.style = style; self.ignoresSafeAreaEdges = ignoresSafeAreaEdges }
    public typealias Body = Never
}
extension _OverlayStyleModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        guard let color = _resolveStyle(style, ctx.env) else { return content(ctx) }
        return content(ctx).map { _LayeredElement(primary: $0, secondary: _FillElement(color), inFront: true, alignment: .center) }
    }
}

extension View {
    public func blendMode(_ blendMode: BlendMode) -> some View { modifier(_BlendModeEffect(blendMode: blendMode)) }
    public func compositingGroup() -> some View { modifier(_CompositingGroupEffect()) }
    public func blur(radius: CGFloat, opaque: Bool = false) -> some View { modifier(_BlurEffect(radius: radius, opaque: opaque)) }
    public func mask<Mask: View>(alignment: Alignment = .center, @ViewBuilder _ mask: () -> Mask) -> some View {
        modifier(_MaskAlignmentEffect(alignment: alignment, mask: mask()))
    }
    public func overlay<V: View>(alignment: Alignment = .center, @ViewBuilder content: () -> V) -> some View {
        modifier(_OverlayModifier(overlay: content(), alignment: alignment))
    }
    public func overlay<S: ShapeStyle>(_ style: S, ignoresSafeAreaEdges edges: Edge.Set = .all) -> some View {
        modifier(_OverlayStyleModifier(style: style, ignoresSafeAreaEdges: edges))
    }
    public func drawingGroup(opaque: Bool = false, colorMode: ColorRenderingMode = .nonLinear) -> some View {
        // An offscreen-rendering hint: the views are drawn directly, which gives the same picture.
        modifier(_CompositingGroupEffect())
    }
    public func colorEffect(_ shader: Shader, isEnabled: Bool = true) -> some View {
        modifier(_ColorEffect(shader: isEnabled ? shader : nil))
    }
    public func redacted(reason: RedactionReasons) -> some View {
        if !reason.isEmpty { _unsupported("redacted(reason:) (the view is drawn unredacted)") }
        return self
    }
    public func symbolVariant(_ variant: SymbolVariants) -> some View {
        modifier(_EnvironmentKeyTransformModifier<SymbolVariants>(keyPath: \.symbolVariants, transform: { $0.bits |= variant.bits }))
    }
}

// MARK: - Text settings through the environment

extension View {
    public func lineLimit(_ number: Int?) -> some View { modifier(_EnvironmentKeyWritingModifier(keyPath: \.lineLimit, value: number)) }
    public func lineSpacing(_ lineSpacing: CGFloat) -> some View { modifier(_EnvironmentKeyWritingModifier(keyPath: \.lineSpacing, value: lineSpacing)) }
    public func truncationMode(_ mode: Text.TruncationMode) -> some View { modifier(_EnvironmentKeyWritingModifier(keyPath: \.truncationMode, value: mode)) }
    public func fontWeight(_ weight: Font.Weight?) -> some View {
        modifier(_EnvironmentKeyTransformModifier<Font?>(keyPath: \.font, transform: { font in
            if let weight = weight { font = (font ?? .body).weight(weight) }
        }))
    }
    public func bold(_ isActive: Bool = true) -> some View {
        modifier(_EnvironmentKeyTransformModifier<Font?>(keyPath: \.font, transform: { font in
            if isActive { font = (font ?? .body).weight(.bold) }
        }))
    }
    public func monospaced(_ isActive: Bool = true) -> some View {
        modifier(_EnvironmentKeyTransformModifier<Font?>(keyPath: \.font, transform: { font in
            if isActive { font = (font ?? .body)._monospaced() }
        }))
    }
    public func monospacedDigit() -> some View {
        modifier(_EnvironmentKeyTransformModifier<Font?>(keyPath: \.font, transform: { font in
            font = (font ?? .body).monospacedDigit()
        }))
    }
    public func dynamicTypeSize(_ size: DynamicTypeSize) -> some View { self }      // macOS does not scale text by this setting
    public func dynamicTypeSize<T: RangeExpression>(_ range: T) -> some View where T.Bound == DynamicTypeSize { self }
}

extension Font {
    public func monospacedDigit() -> Font {
        guard let system = provider as? _SystemFontBox else {
            _unsupported("monospaced digits on a custom font")
            return self
        }
        return Font(box: _SystemFontBox(size: system.size, weight: system.weight, design: system.design,
                                        italic: system.italic, fixedDigits: true))
    }
    internal func _monospaced() -> Font {
        if let system = provider as? _SystemFontBox {
            return Font(box: _SystemFontBox(size: system.size, weight: system.weight, design: .monospaced, italic: system.italic))
        }
        return self
    }
}

// MARK: - Lifecycle: change, publishers, tasks

extension View {
    public func onChange<V: Equatable>(of value: V, initial: Bool = false, _ action: @escaping () -> Void) -> some View {
        modifier(_ChangeModifier(value: value, initial: initial, action: { _, _ in action() }))
    }
}

internal final class _SubscriptionSlot<P: Publisher> {
    weak var source: AnyObject?
    var generation: UInt = 0
    var cancellable: AnyCancellable?
    var action: ((P.Output) -> Void)?
}
internal struct _SubscriptionModifier<P: Publisher>: ViewModifier, _PrimitiveModifier where P.Failure == Never {
    let publisher: P
    let action: (P.Output) -> Void
    typealias Body = Never
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let slot: _SubscriptionSlot<P> = ctx.host.slot(ctx.path.appending(-4100)) { _SubscriptionSlot() }
        slot.action = action
        // Only reference publishers have a stable object identity. Bridging a
        // value such as Just or AnyPublisher would create a fresh box on every
        // resolve and could repeatedly deliver the same initial value.
        let source: AnyObject? = P.self is AnyObject.Type ? publisher as AnyObject : nil
        if slot.cancellable == nil || slot.source !== source {
            slot.generation &+= 1
            let generation = slot.generation
            slot.source = source
            slot.cancellable?.cancel()
            // An old subscription can already have values queued, even after
            // cancellation or an A -> B -> A switch. Check on the main queue.
            slot.cancellable = publisher.sink { [weak slot] value in
                DispatchQueue.main.async {
                    guard let slot = slot, slot.generation == generation else { return }
                    slot.action?(value)
                }
            }
        }
        // Two chained onReceive modifiers need separate subscription slots.
        return content(ctx.child(0))
    }
}

internal final class _TaskSlot {
    var task: Task<Void, Never>?
    deinit { task?.cancel() }
}
extension View {
    public func onReceive<P: Publisher>(_ publisher: P, perform action: @escaping (P.Output) -> Void) -> some View where P.Failure == Never {
        SubscriptionView(content: self, publisher: publisher, action: action)
    }
    public func task(priority: TaskPriority = .userInitiated, _ action: @escaping @Sendable () async -> Void) -> some View {
        modifier(_TaskModifier(priority: priority, action: action))
    }
}

// MARK: - Preferences, geometry observation

@frozen
public struct _PreferenceActionModifier<Key: PreferenceKey>: ViewModifier where Key.Value: Equatable {
    public var action: (Key.Value) -> Void
    @inlinable public init(action: @escaping (Key.Value) -> Void) { self.action = action }
    public typealias Body = Never
}
// Lifetime follows view identity, independently of the current reader and
// closure. Several size queries can precede one final placement.
private final class _PreferenceObservation<K: PreferenceKey> where K.Value: Equatable {
    private var last = K.defaultValue
    private var current: _PreferenceReader<K>?
    private var action: ((K.Value) -> Void)?
    private var queued = false

    func observe(_ reader: _PreferenceReader<K>, _ ctx: _Context, _ callback: @escaping (K.Value) -> Void) {
        current = reader
        action = callback
        reader.onReplacement = { [weak self, host = ctx.host.ref] in
            if let host = host.target { self?.schedule(host) }
        }
        schedule(ctx.host)
    }

    private func schedule(_ host: _Host) {
        guard !queued else { return }
        queued = true
        host.afterPlacement.append { [weak self, host = host.ref] in
            guard let self = self, let host = host.target else { return }
            self.queued = false
            guard !host.resolving else { self.schedule(host); return }
            guard let reader = self.current, let callback = self.action else { return }
            let next = reader.value
            guard self.last != next else { return }
            // Publishing may synchronously invalidate and lay out this host.
            // Never clear pending work or write an old value after that call.
            self.last = next
            callback(next)
        }
    }
}

extension _PreferenceActionModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let slot = ctx.host.slot(ctx.path.appending(-729)) { _PreferenceObservation<Key>() }
        let reader = ctx.host.slot(ctx.path.appending(-7402)) { _PreferenceReader<Key>() }
        var inner = ctx
        reader.install(in: &inner.env)
        let nodes = content(inner)
        slot.observe(reader, ctx, action)
        return nodes
    }
}

@frozen
public struct _AlignmentWritingModifier: ViewModifier {
    @usableFromInline internal let key: AlignmentKey
    @usableFromInline internal let computeValue: (ViewDimensions) -> CGFloat
    @inlinable internal init(key: AlignmentKey, computeValue: @escaping (ViewDimensions) -> CGFloat) {
        self.key = key
        self.computeValue = computeValue
    }
    public typealias Body = Never
}
/// Gives one guide of its child another place.
internal final class _GuideElement: _WrapperElement {
    let key: AlignmentKey, computeValue: (ViewDimensions) -> CGFloat
    init(_ child: _Element, _ key: AlignmentKey, _ computeValue: @escaping (ViewDimensions) -> CGFloat) { self.key = key; self.computeValue = computeValue; super.init(child) }
    override func guide(_ asked: AlignmentKey, in size: CGSize) -> CGFloat? {
        guard asked == key else { return child.guide(asked, in: size) }
        let value = computeValue(ViewDimensions(size, child))
        return value.isFinite ? value : nil
    }
}
extension _AlignmentWritingModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        _writtenGuides.insert(key)
        return content(ctx).map { _GuideElement($0, key, computeValue) }
    }
}

@frozen
public struct _CoordinateSpaceModifier<Name: Hashable>: ViewModifier, Equatable {
    public var name: Name
    @inlinable public init(name: Name) { self.name = name }
    public typealias Body = Never
}
extension _CoordinateSpaceModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let source = ctx.host.slot(ctx.path.appending(-722)) { _SpaceOrigin() }
        var inner = ctx
        inner.env[_SpacesKey.self][AnyHashable(name)] = source
        return _together(content(inner)) { _NamedSpaceElement($0, source: source) }
    }
}

extension View {
    public func onPreferenceChange<K: PreferenceKey>(_ key: K.Type = K.self, perform action: @escaping (K.Value) -> Void) -> some View where K.Value: Equatable {
        modifier(_PreferenceActionModifier<K>(action: action))
    }
    public func anchorPreference<A, K: PreferenceKey>(key: K.Type = K.self, value: Anchor<A>.Source, transform: @escaping (Anchor<A>) -> K.Value) -> some View {
        modifier(_AnchorWritingModifier<A, K>(source: value, transform: transform))
    }
    public func alignmentGuide(_ g: HorizontalAlignment, computeValue: @escaping (ViewDimensions) -> CGFloat) -> some View {
        modifier(_AlignmentWritingModifier(key: g.key, computeValue: computeValue))
    }
    public func alignmentGuide(_ g: VerticalAlignment, computeValue: @escaping (ViewDimensions) -> CGFloat) -> some View {
        modifier(_AlignmentWritingModifier(key: g.key, computeValue: computeValue))
    }
    public func coordinateSpace(_ name: NamedCoordinateSpace) -> some View { modifier(_CoordinateSpaceModifier(name: name.name)) }
    public func onGeometryChange<T: Equatable>(for type: T.Type, of transform: @escaping (GeometryProxy) -> T, action: @escaping (T, T) -> Void) -> some View {
        modifier(_MeasureModifier(transform: transform, action: action))
    }
    public func layoutValue<K: LayoutValueKey>(key: K.Type, value: K.Value) -> some View {
        _trait(_LayoutValueTraitKey<K>.self, value)
    }
    public func matchedGeometryEffect<ID: Hashable>(id: ID, in namespace: Namespace.ID, properties: MatchedGeometryProperties = .frame,
                                                    anchor: UnitPoint = .center, isSource: Bool = true) -> some View {
        // Only matters while views are inserted or removed with an animation; state changes show at once here. (The type is part of the interface.)
        modifier(_MatchedGeometryEffect(id: id, namespace: namespace, args: (properties: properties, anchor: anchor, isSource: isSource)))
    }
    public func containerRelativeFrame(_ axes: Axis.Set, alignment: Alignment = .center, _ length: @escaping (CGFloat, Axis) -> CGFloat) -> some View {
        _unsupported("containerRelativeFrame(_:alignment:_:) (the view keeps its own size)")
        return self
    }
    @inlinable public func safeAreaInset<V: View>(edge: HorizontalEdge, alignment: VerticalAlignment = .center, spacing: CGFloat? = nil, @ViewBuilder content: () -> V) -> some View {
        modifier(_InsetViewModifier(content: content(), edge: edge == .leading ? .leading : .trailing, regions: .container, spacing: spacing, alignmentKey: alignment.key))
    }
}

public protocol LayoutValueKey {
    associatedtype Value
    static var defaultValue: Value { get }
}
public struct _LayoutValueTraitKey<K: LayoutValueKey>: _ViewTraitKey {
    public static var defaultValue: K.Value { K.defaultValue }
}

// MARK: - Animation (state changes apply at once; nothing is interpolated yet)

@frozen
public struct _AnimationModifier<Value: Equatable>: ViewModifier {
    public var animation: Animation?
    public var value: Value
    @inlinable public init(animation: Animation?, value: Value) { self.animation = animation; self.value = value }
    public typealias Body = Never
}
extension _AnimationModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] { content(ctx) }
}

extension View {
    public func animation<V: Equatable>(_ animation: Animation?, value: V) -> some View {
        modifier(_AnimationModifier(animation: animation, value: value))
    }
    public func animation<V: View>(_ animation: Animation?, @ViewBuilder body: (PlaceholderContentView<Self>) -> V) -> some View {
        body(PlaceholderContentView(self))
    }
    // (R562: the type is part of the interface, the application builds on it. With `self` a view with a transition had another size than Logic expects:
    // a crash when a Session Player track was made. The change itself shows at once here.)
    public func transition(_ t: AnyTransition) -> some View { _trait(TransitionTraitKey.self, t) }
    public func keyframeAnimator<Value, Trigger: Equatable, Content: View, K: Keyframes>(
        initialValue: Value, trigger: Trigger,
        @ViewBuilder content: @escaping @Sendable (PlaceholderContentView<Self>, Value) -> Content,
        @_KeyframesPassthrough keyframes: @escaping (Value) -> K) -> some View where Value == K.Value {
        _unsupported("keyframeAnimator (the view is shown with its initial value)")
        return content(PlaceholderContentView(self), initialValue)
    }
}
@resultBuilder
public struct _KeyframesPassthrough {
    public static func buildBlock<K: Keyframes>(_ k: K) -> K { k }
}

// MARK: - Input: hover, press, keyboard, drag (those not wired to events yet say so)

/// The key that presses the first button inside, or what Escape does while the view has the keyboard.
internal final class _ShortcutElement: _WrapperElement {
    let shortcut: KeyboardShortcut?, exit: (() -> Void)?
    init(_ child: _Element, _ shortcut: KeyboardShortcut?, _ exit: (() -> Void)?) { self.shortcut = shortcut; self.exit = exit; super.init(child) }
    var button: _ButtonElement? {
        var found: _ButtonElement?
        child.walk { if found == nil, let button = $0 as? _ButtonElement { found = button } }
        return found
    }
}
internal struct _ShortcutModifier: ViewModifier, _PrimitiveModifier {
    let shortcut: KeyboardShortcut?, exit: (() -> Void)?
    typealias Body = Never
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        guard shortcut != nil || exit != nil else { return content(ctx) }
        var inner = ctx
        if let s = shortcut, s.key == .return, s.modifiers.isEmpty { inner.env[_DefaultActionKey.self] = true }
        return _each(content(inner), ctx.path) { child, _ in _ShortcutElement(child, shortcut, exit) }
    }
}

extension View {
    public func onContinuousHover<S: CoordinateSpaceProtocol>(coordinateSpace: S = .local, perform action: @escaping (HoverPhase) -> Void) -> some View {
        _unsupported("onContinuousHover (pointer positions are not reported; onHover works)")
        return self
    }
    public func onLongPressGesture(minimumDuration: Double = 0.5, maximumDistance: CGFloat = 10, pressing: ((Bool) -> Void)? = nil,
                                   perform action: @escaping () -> Void) -> some View {
        _unsupported("onLongPressGesture (never recognised)")
        return self
    }
    public func keyboardShortcut(_ key: KeyEquivalent, modifiers: EventModifiers = .command) -> some View {
        modifier(_ShortcutModifier(shortcut: KeyboardShortcut(key, modifiers: modifiers), exit: nil))
    }
    public func keyboardShortcut(_ shortcut: KeyboardShortcut) -> some View {
        modifier(_ShortcutModifier(shortcut: shortcut, exit: nil))
    }
    public func onExitCommand(perform action: (() -> Void)?) -> some View {
        modifier(_ShortcutModifier(shortcut: nil, exit: action))
    }
    public func onSubmit(of triggers: SubmitTriggers = .text, _ action: @escaping () -> Void) -> some View {
        modifier(_EnvironmentChange { $0[_SubmitKey.self] = $0[_SubmitKey.self] + [(triggers, action)] })
    }
    public func onDrag(_ data: @escaping () -> NSItemProvider) -> some View {
        modifier(_DragSourceModifier(data: data, preview: nil))
    }
    public func focused(_ condition: FocusState<Bool>.Binding) -> some View {
        modifier(_FocusedModifier(binding: condition, value: true, reset: false))
    }
    public func focusEffectDisabled(_ disabled: Bool = true) -> some View { self }   // this runtime draws no focus ring around SwiftUI views
    public func buttonRepeatBehavior(_ behavior: ButtonRepeatBehavior) -> some View {
        if behavior == .enabled { _unsupported("buttonRepeatBehavior(.enabled) (buttons fire once per click)") }
        return self
    }
    public func allowsWindowActivationEvents(_ value: Bool? = true) -> some View { self }  // clicks already reach views of inactive windows
    public func staticAllowsWindowActivationEvents() -> some View { self }
    public func menuIndicator(_ visibility: Visibility) -> some View {
        modifier(_EnvironmentKeyWritingModifier(keyPath: \.menuIndicatorVisibility, value: visibility))
    }
}

// MARK: - Scrolling, lists, grids, forms (options of containers)

extension View {
    public func scrollDisabled(_ disabled: Bool) -> some View {
        modifier(_DisableScroll(disabled: disabled))
    }
    public func scrollPosition(_ position: Binding<ScrollPosition>, anchor: UnitPoint? = nil) -> some View {
        modifier(_ScrollBindingModifier(binding: position))
    }
    public func scrollIndicators(_ visibility: ScrollIndicatorVisibility, axes: Axis.Set = [.vertical, .horizontal]) -> some View {
        modifier(_EnvironmentChange {
            var hidden = $0[_HiddenScrollersKey.self]
            if visibility == .hidden || visibility == .never { hidden.formUnion(axes) } else { hidden.subtract(axes) }
            $0[_HiddenScrollersKey.self] = hidden
        })
    }
    public func scrollIndicatorsFlash(onAppear: Bool) -> some View { self }
    public func scrollClipDisabled(_ disabled: Bool = true) -> some View {
        modifier(_EnvironmentChange { $0[_ScrollUnclippedKey.self] = disabled })
    }
    public func scrollBounceBehavior(_ behavior: ScrollBounceBehavior, axes: Axis.Set = [.vertical]) -> some View { self }  // Windows scrolling does not bounce
    public func onScrollPhaseChange(_ action: @escaping (ScrollPhase, ScrollPhase, ScrollPhaseChangeContext) -> Void) -> some View {
        _unsupported("onScrollPhaseChange (the action never runs)")
        return self
    }
    public func onScrollGeometryChange<T: Equatable>(for type: T.Type, of transform: @escaping (ScrollGeometry) -> T, action: @escaping (T, T) -> Void) -> some View {
        modifier(_ScrollMeasure(transform: transform, action: action))
    }
    public func contentMargins(_ edges: Edge.Set = .all, _ length: CGFloat?, for placement: ContentMarginPlacement = .automatic) -> some View {
        modifier(_EnvironmentChange {
            var margins = $0[_ScrollMarginsKey.self]
            func set(_ insets: inout EdgeInsets) {
                if edges.contains(.top) { insets.top = length ?? 0 }
                if edges.contains(.leading) { insets.leading = length ?? 0 }
                if edges.contains(.bottom) { insets.bottom = length ?? 0 }
                if edges.contains(.trailing) { insets.trailing = length ?? 0 }
            }
            if placement.raw != 2 { set(&margins.content) }
            if placement.raw != 1 { set(&margins.scrollers) }
            $0[_ScrollMarginsKey.self] = margins
        })
    }
    public func listRowSeparatorTint(_ color: Color?, edges: VerticalEdge.Set = .all) -> some View {
        if color != nil { _unsupported("listRowSeparatorTint (separators keep the standard colour)") }
        return self
    }
    public func listSectionSeparator(_ visibility: Visibility, edges: VerticalEdge.Set = .all) -> some View { self }
    public func gridCellColumns(_ count: Int) -> some View {
        modifier(_GridCellSizeModifier(columns: count))
    }
}

// MARK: - Presentation and window chrome

extension View {
    public func navigationTitle(_ title: Text) -> some View {
        modifier(_NavigationTitleModifier(title: title))
    }
    public func navigationTitle(_ titleKey: LocalizedStringKey) -> some View { navigationTitle(Text(titleKey)) }
    public func navigationTitle<S: StringProtocol>(_ title: S) -> some View { navigationTitle(Text(title)) }
    public func navigationDestination<D: Hashable, C: View>(for data: D.Type, @ViewBuilder destination: @escaping (D) -> C) -> some View {
        modifier(_NavigationDestination(destination: destination))
    }
    public func searchable(text: Binding<String>, placement: SearchFieldPlacement = .automatic, prompt: Text? = nil) -> some View {
        modifier(_SearchableModifier(text: text, prompt: prompt))
    }
    public func sheet<Content: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping () -> Content) -> some View {
        modifier(_SheetModifier(isPresented: isPresented, onDismiss: onDismiss, content: content))
    }
    public func alert(isPresented: Binding<Bool>, content: () -> Alert) -> some View {
        _alertNow(isPresented, content)
    }
    public func alert<A: View>(_ titleKey: LocalizedStringKey, isPresented: Binding<Bool>, @ViewBuilder actions: () -> A) -> some View {
        _alertNow(Text(titleKey), isPresented, actions, { EmptyView() })
    }
    public func alert<S: StringProtocol, A: View>(_ title: S, isPresented: Binding<Bool>, @ViewBuilder actions: () -> A) -> some View {
        _alertNow(Text(title), isPresented, actions, { EmptyView() })
    }
    public func alert<A: View, M: View>(_ titleKey: LocalizedStringKey, isPresented: Binding<Bool>, @ViewBuilder actions: () -> A, @ViewBuilder message: () -> M) -> some View {
        _alertNow(Text(titleKey), isPresented, actions, message)
    }
    public func alert<S: StringProtocol, A: View, M: View>(_ title: S, isPresented: Binding<Bool>, @ViewBuilder actions: () -> A, @ViewBuilder message: () -> M) -> some View {
        _alertNow(Text(title), isPresented, actions, message)
    }
    public func previewInterfaceOrientation(_ value: InterfaceOrientation) -> some View { self }   // Xcode previews only
    public static func _printChanges() {}
}

// MARK: - Accessibility (recorded for the view; not yet published to Windows UI Automation)

extension View {
    public func accessibilityHint(_ hint: Text) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        let text = hint._string(EnvironmentValues())
        return modifier(AccessibilityAttachmentModifier { $0.hint = text })
    }
    public func accessibilityLabel(_ labelKey: LocalizedStringKey) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibilityLabel(Text(labelKey))
    }
    public func accessibilityValue(_ valueDescription: Text) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        modifier(AccessibilityAttachmentModifier { _ in })
    }
    public func accessibilityValue(_ valueKey: LocalizedStringKey) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        modifier(AccessibilityAttachmentModifier { _ in })
    }
    public func accessibilityValue<S: StringProtocol>(_ value: S) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        modifier(AccessibilityAttachmentModifier { _ in })
    }
    public func accessibilityAction(_ actionKind: AccessibilityActionKind = .default, _ handler: @escaping () -> Void) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        modifier(AccessibilityAttachmentModifier { $0.actions.append((actionKind, handler)) })
    }
    public func accessibilityAction(named name: Text, _ handler: @escaping () -> Void) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibilityAction(AccessibilityActionKind(named: name), handler)
    }
    public func accessibilityRemoveTraits(_ traits: AccessibilityTraits) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        modifier(AccessibilityAttachmentModifier { _ in })
    }
    public func accessibilityActivationPoint(_ activationPoint: UnitPoint) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        modifier(AccessibilityAttachmentModifier { _ in })
    }
    public func accessibilityAdjustableAction(_ handler: @escaping (AccessibilityAdjustmentDirection) -> Void) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        modifier(AccessibilityAttachmentModifier { _ in })
    }
    public func accessibilityRespondsToUserInteraction(_ respondsToUserInteraction: Bool = true) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        modifier(AccessibilityAttachmentModifier { _ in })
    }
    public func accessibility(identifier: String) -> ModifiedContent<Self, AccessibilityAttachmentModifier> { accessibilityIdentifier(identifier) }
    public func accessibility(label: Text) -> ModifiedContent<Self, AccessibilityAttachmentModifier> { accessibilityLabel(label) }
    public func accessibility(value: Text) -> ModifiedContent<Self, AccessibilityAttachmentModifier> { accessibilityValue(value) }
    public func accessibility(hidden: Bool) -> ModifiedContent<Self, AccessibilityAttachmentModifier> { accessibilityHidden(hidden) }
    public func accessibilityActions<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        modifier(AccessibilityAttachmentModifier { _ in })
    }
    public func accessibilityFocused<Value: Hashable>(_ binding: AccessibilityFocusState<Value>.Binding, equals value: Value) -> some View { self }
    public func accessibilityFocused(_ condition: AccessibilityFocusState<Bool>.Binding) -> some View { self }
}
