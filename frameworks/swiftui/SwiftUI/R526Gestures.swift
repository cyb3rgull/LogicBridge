// LogicBridge SwiftUI — R526Gestures.swift
// R526: spatial tap and spatial event gestures (recognised by the pointer session in Gestures.swift), simultaneous
// and rotation gestures, the default graph entry of custom gestures; GraphicsContext filters and gradient shadings.
import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import AppKit

// MARK: - Gestures

/// Apple's `static Gesture._makeGesture(gesture:inputs:)` default for `Value == Body.Value` (attribute-graph entry, unused
/// here). R526 v2 declared it as a constrained protocol-extension member, which changed how R505-built clients' custom,
/// body-defined gestures were recognised (probes custom_gesture 3, custom_state 2, gesture 2). It is exported under
/// its mangled name as a free function instead, so it takes no part in witness or overload selection. All arguments
/// and the result are empty structs; the generic metadata/witness-table registers and the self metatype are ignored.
@_silgen_name("$s7SwiftUI7GesturePAA4Body_5ValueQZAERtzrlE05_makeC07gesture6inputsAA01_C7OutputsVyAGGAA06_GraphE0VyxG_AA01_C6InputsVtFZ")
public func _lbGestureBodyValueMakeGesture<G: Gesture>(gesture: _GraphValue<G>, inputs: _GestureInputs) -> _GestureOutputs<G.Value> where G.Value == G.Body.Value {
    _GestureOutputs()
}

/// A tap that reports where it happened.
public struct SpatialTapGesture: Gesture {
    public struct Value: Equatable, @unchecked Sendable {
        public var location: CGPoint
        public init(location: CGPoint) { self.location = location }
        public static func == (a: Value, b: Value) -> Bool { a.location.x == b.location.x && a.location.y == b.location.y }
    }
    public var count: Int
    public var coordinateSpace: CoordinateSpace
    public init<C: CoordinateSpaceProtocol>(count: Int = 1, coordinateSpace: C = .local) {
        self.count = count
        self.coordinateSpace = coordinateSpace.coordinateSpace
    }
    public typealias Body = Never
}
extension SpatialTapGesture: _ChoiceSource {
    func _choices(_ ctx: _Context, depth: Int) -> [_GestureChoice]? {
        [_GestureChoice(kind: .spatialTap(max(1, count), coordinateSpace))]
    }
}

/// Pointer events with their phases: the primary button stream of the mouse (one event at a time on a Mac).
public struct SpatialEventCollection: Collection, Equatable {
    public struct Event: Identifiable, Equatable {
        public struct ID: Hashable {
            internal var raw: Int
        }
        public enum Phase: Equatable {
            case active
            case ended
            case cancelled
        }
        public var id: SpatialEventCollection.Event.ID
        public var timestamp: TimeInterval
        public var phase: SpatialEventCollection.Event.Phase
        public var location: CGPoint
        public var modifierKeys: EventModifiers
        public static func == (a: Event, b: Event) -> Bool {
            a.id == b.id && a.timestamp == b.timestamp && a.phase == b.phase && a.location.x == b.location.x && a.location.y == b.location.y
                && a.modifierKeys == b.modifierKeys
        }
    }
    public struct Index: Comparable {
        internal var raw: Int
        public static func < (a: Index, b: Index) -> Bool { a.raw < b.raw }
    }
    public struct Iterator: IteratorProtocol {
        internal var events: [Event]
        internal var position = 0
        public mutating func next() -> Event? {
            guard position < events.count else { return nil }
            defer { position += 1 }
            return events[position]
        }
    }
    internal var events: [Event]
    internal init(_ events: [Event]) { self.events = events }
    public var startIndex: Index { Index(raw: 0) }
    public var endIndex: Index { Index(raw: events.count) }
    public func index(after i: Index) -> Index { Index(raw: i.raw + 1) }
    public subscript(position: Index) -> Event { events[position.raw] }
    public subscript(id: Event.ID) -> Event? { events.first { $0.id == id } }
    public func makeIterator() -> Iterator { Iterator(events: events) }
}

public struct SpatialEventGesture: Gesture {
    public typealias Value = SpatialEventCollection
    public typealias Body = Never
    public let coordinateSpace: any CoordinateSpaceProtocol
    public init(coordinateSpace: any CoordinateSpaceProtocol = .local) { self.coordinateSpace = coordinateSpace }
}
extension SpatialEventGesture: _ChoiceSource {
    func _choices(_ ctx: _Context, depth: Int) -> [_GestureChoice]? {
        [_GestureChoice(kind: .spatialEvents(coordinateSpace.coordinateSpace))]
    }
}

/// Trackpad rotation. The Windows host delivers no rotation events, so the gesture is never recognised (reported).
public struct RotationGesture: Gesture {
    public var minimumAngleDelta: Angle
    public init(minimumAngleDelta: Angle = .degrees(1)) { self.minimumAngleDelta = minimumAngleDelta }
    public typealias Value = Angle
    public typealias Body = Never
}
extension RotationGesture: _ChoiceSource {
    func _choices(_ ctx: _Context, depth: Int) -> [_GestureChoice]? {
        _unsupported("RotationGesture (no trackpad rotation events on this host; never recognised)")
        return []
    }
}

@frozen
public struct SimultaneousGesture<First: Gesture, Second: Gesture>: Gesture {
    @frozen
    public struct Value {
        public var first: First.Value?
        public var second: Second.Value?
    }
    public var first: First
    public var second: Second
    @inlinable public init(_ first: First, _ second: Second) {
        self.first = first
        self.second = second
    }
    public typealias Body = Never
}
extension SimultaneousGesture.Value: Equatable where First.Value: Equatable, Second.Value: Equatable {}
extension SimultaneousGesture: _ChoiceSource {
    // Both gestures are offered to the pointer session; the one that recognises the stream reports its value (the
    // other component is nil). Two recognisers do not run on one stream at the same time here.
    func _choices(_ ctx: _Context, depth: Int) -> [_GestureChoice]? {
        let a = _pointerChoices(first, ctx.child(0), depth: depth) ?? []
        let b = _pointerChoices(second, ctx.child(1), depth: depth) ?? []
        if a.isEmpty && b.isEmpty { return nil }
        return a.map { $0.wrapped { (v: First.Value) in Value(first: v, second: nil) } }
             + b.map { $0.wrapped { (v: Second.Value) in Value(first: nil, second: v) } }
    }
}
extension Gesture {
    @inlinable public func simultaneously<Other: Gesture>(with other: Other) -> SimultaneousGesture<Self, Other> {
        SimultaneousGesture(self, other)
    }
}

// MARK: - GraphicsContext filters and shadings

extension GraphicsContext {
    @frozen
    public struct BlendMode: RawRepresentable, Equatable {
        public let rawValue: Int32
        @inlinable public init(rawValue: Int32) { self.rawValue = rawValue }
        @inlinable public static var normal: BlendMode { BlendMode(rawValue: 0) }
        @inlinable public static var multiply: BlendMode { BlendMode(rawValue: 1) }
        @inlinable public static var screen: BlendMode { BlendMode(rawValue: 2) }
        @inlinable public static var overlay: BlendMode { BlendMode(rawValue: 3) }
        @inlinable public static var darken: BlendMode { BlendMode(rawValue: 4) }
        @inlinable public static var lighten: BlendMode { BlendMode(rawValue: 5) }
        @inlinable public static var plusLighter: BlendMode { BlendMode(rawValue: 27) }
    }
    @frozen
    public struct BlurOptions: OptionSet {
        public let rawValue: UInt32
        @inlinable public init(rawValue: UInt32) { self.rawValue = rawValue }
        @inlinable public static var opaque: BlurOptions { BlurOptions(rawValue: 2) }
        @inlinable public static var dithersResult: BlurOptions { BlurOptions(rawValue: 8) }
    }
    @frozen
    public struct ShadowOptions: OptionSet {
        public let rawValue: UInt32
        @inlinable public init(rawValue: UInt32) { self.rawValue = rawValue }
        @inlinable public static var shadowAbove: ShadowOptions { ShadowOptions(rawValue: 1) }
        @inlinable public static var shadowOnly: ShadowOptions { ShadowOptions(rawValue: 2) }
        @inlinable public static var invertsAlpha: ShadowOptions { ShadowOptions(rawValue: 4) }
        @inlinable public static var disablesGroup: ShadowOptions { ShadowOptions(rawValue: 8) }
    }
    @frozen
    public struct FilterOptions: OptionSet {
        public let rawValue: UInt32
        @inlinable public init(rawValue: UInt32) { self.rawValue = rawValue }
        @inlinable public static var linearColor: FilterOptions { FilterOptions(rawValue: 1) }
    }

    /// Filters applied to what is drawn after `addFilter`: blur and shadows are drawn; other kinds are not offered.
    public struct Filter {
        internal enum Kind {
            case blur(radius: CGFloat)
            case shadow(color: Color, radius: CGFloat, x: CGFloat, y: CGFloat, blendMode: BlendMode, options: ShadowOptions)
        }
        internal var kind: Kind
        public static func blur(radius: CGFloat, options: BlurOptions = BlurOptions()) -> Filter { Filter(kind: .blur(radius: radius)) }
        public static func shadow(color: Color = Color(.sRGBLinear, white: 0, opacity: 0.33), radius: CGFloat, x: CGFloat = 0, y: CGFloat = 0,
                                  blendMode: BlendMode = .normal, options: ShadowOptions = ShadowOptions()) -> Filter {
            Filter(kind: .shadow(color: color, radius: radius, x: x, y: y, blendMode: blendMode, options: options))
        }
    }

    public mutating func addFilter(_ filter: Filter, options: FilterOptions = FilterOptions()) {
        if !isKnownUniquelyReferenced(&storage) { storage = Storage(copying: storage) }
        storage.filters.append(filter)
    }

    /// Draws the shadow filters of `outline` (and its blur, if any) the way this module draws shape-style shadows
    /// (_PathShadow: an offset copy with feathered edges; CG shadows are not used). Returns whether the sharp shape
    /// is still to be drawn (not when a blur or a shadow-only filter replaced it).
    internal func _lbDrawFilters(_ outline: Path, _ box: NSColorBox) -> Bool {
        var blur: CGFloat = 0
        var shadowOnly = false
        let dc = _DrawContext()
        for filter in storage.filters {
            switch filter.kind {
            case .blur(let radius): blur += max(0, radius)
            case .shadow(let color, let radius, let x, let y, _, let options):
                let ink = color.provider.resolve(environment).color
                _PathShadow(style: .drop(color: color, radius: radius, x: x, y: y), ink: ink).draw(outline, dc)
                if options.contains(.shadowOnly) { shadowOnly = true }
            }
        }
        if blur > 0 && !shadowOnly {
            // A blurred shape: drawn softened (feathered edges), with its first colour for gradients.
            _PathShadow(style: .drop(color: Color(box.color), radius: blur, x: 0, y: 0), ink: box.color).draw(outline, dc)
            return false
        }
        return !shadowOnly
    }
}

extension GraphicsContext.Shading {
    public static func radialGradient(_ gradient: Gradient, center: CGPoint, startRadius: CGFloat, endRadius: CGFloat,
                                      options: GraphicsContext.GradientOptions = GraphicsContext.GradientOptions()) -> GraphicsContext.Shading {
        _lbShading(gradient, center: center) { unit in
            _RadialSpec(center: unit, start: startRadius, end: endRadius, fractional: false)
        }
    }
    public static func conicGradient(_ gradient: Gradient, center: CGPoint, angle: Angle = Angle(),
                                     options: GraphicsContext.GradientOptions = GraphicsContext.GradientOptions()) -> GraphicsContext.Shading {
        GraphicsContext.Shading(paint: { env, r in
            guard let first = gradient.stops.first else { return nil }
            let colors = gradient.stops.map { $0.color.provider.resolve(env).color }
            var box = first.color.provider.resolve(env)
            let unit = UnitPoint(x: (center.x - r.origin.x) / max(r.size.width, 0.0001), y: (center.y - r.origin.y) / max(r.size.height, 0.0001))
            let paint = _GradientPaint(colors: colors, locations: gradient.stops.map { $0.location }, start: unit, end: unit)
            paint.conic = _ConicSpec(center: unit, angle: CGFloat(angle.radians))
            box.gradient = paint
            return box
        })
    }
    internal static func _lbShading(_ gradient: Gradient, center: CGPoint, _ spec: @escaping (UnitPoint) -> _RadialSpec) -> GraphicsContext.Shading {
        GraphicsContext.Shading(paint: { env, r in
            guard let first = gradient.stops.first else { return nil }
            let colors = gradient.stops.map { $0.color.provider.resolve(env).color }
            var box = first.color.provider.resolve(env)
            let unit = UnitPoint(x: (center.x - r.origin.x) / max(r.size.width, 0.0001), y: (center.y - r.origin.y) / max(r.size.height, 0.0001))
            let paint = _GradientPaint(colors: colors, locations: gradient.stops.map { $0.location }, start: unit, end: unit)
            paint.radial = spec(unit)
            box.gradient = paint
            return box
        })
    }
}

/// An angular gradient around a centre, starting at `angle`, drawn as thin wedges.
internal struct _ConicSpec {
    var center: UnitPoint
    var angle: CGFloat
    func draw(colors: [NSColor], locations: [CGFloat], in rect: CGRect) {
        let rgb = colors.map { $0.usingColorSpaceName("NSCalibratedRGBColorSpace") ?? NSColor.black }
        guard !rgb.isEmpty else { return }
        let c = CGPoint(x: rect.origin.x + rect.size.width * center.x, y: rect.origin.y + rect.size.height * center.y)
        let corners = [rect.origin, CGPoint(x: rect._maxX, y: rect.origin.y), CGPoint(x: rect.origin.x, y: rect._maxY), CGPoint(x: rect._maxX, y: rect._maxY)]
        var radius: CGFloat = 0
        for corner in corners {
            let dx: CGFloat = corner.x - c.x
            let dy: CGFloat = corner.y - c.y
            radius = max(radius, (dx * dx + dy * dy).squareRoot())
        }
        func color(at t: CGFloat) -> NSColor {
            if t <= locations.first ?? 0 { return rgb[0] }
            for i in 1..<min(rgb.count, locations.count) where t <= locations[i] {
                let lo = locations[i - 1], hi = locations[i]
                let f: CGFloat = hi > lo ? (t - lo) / (hi - lo) : 0
                let p = rgb[i - 1], q = rgb[i]
                let r: CGFloat = p.redComponent + (q.redComponent - p.redComponent) * f
                let g: CGFloat = p.greenComponent + (q.greenComponent - p.greenComponent) * f
                let b: CGFloat = p.blueComponent + (q.blueComponent - p.blueComponent) * f
                let a: CGFloat = p.alphaComponent + (q.alphaComponent - p.alphaComponent) * f
                return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
            }
            return rgb[rgb.count - 1]
        }
        let steps = 180
        for i in 0..<steps {
            let a0 = angle + CGFloat(i) / CGFloat(steps) * 2 * .pi
            let a1 = angle + CGFloat(i + 1) / CGFloat(steps) * 2 * .pi + 0.004
            let wedge = NSBezierPath()
            wedge.move(to: c)
            wedge.line(to: CGPoint(x: c.x + cos(a0) * radius, y: c.y + sin(a0) * radius))
            wedge.line(to: CGPoint(x: c.x + cos(a1) * radius, y: c.y + sin(a1) * radius))
            wedge.close()
            color(at: (CGFloat(i) + 0.5) / CGFloat(steps)).setFill()
            wedge.fill()
        }
    }
}
