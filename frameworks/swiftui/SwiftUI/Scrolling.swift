// LogicBridge SwiftUI — Scrolling.swift
// ScrollView, the lazy stacks and LazyVGrid. Public names, generic signatures and initialisers follow Apple's interface
// (Logic Pro's code calls them); the implementation is this module's element tree. "Lazy" containers build all of their
// children at once here: what is shown is the same, only the moment children are made differs.
import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import AppKit

// MARK: - Scrolling elements

/// Elements that move their content when the scroll wheel turns over them.
internal protocol _ScrollableElement: AnyObject {
    /// Returns whether the content moved.
    func scroll(dx: CGFloat, dy: CGFloat) -> Bool
}

extension _ListElement: _ScrollableElement {
    func scroll(dx: CGFloat, dy: CGFloat) -> Bool { scroll(by: dy) }
}

internal final class _ScrollOffsetSlot { var x: CGFloat = 0; var y: CGFloat = 0 }

internal final class _ScrollElement: _Element, _ScrollableElement {
    let content: _Element
    let axes: Axis.Set
    let showsIndicators: Bool
    let slot: _ScrollOffsetSlot
    var wheelEnabled = true
    /// R562: axes without scrollers, room around the content and the scrollers, and whether content is shown beyond the edges.
    var hiddenScrollers: Axis.Set = []
    var margins = _ScrollMargins()
    var clips = true
    private var contentSize = _zeroSize
    init(_ content: _Element, axes: Axis.Set, showsIndicators: Bool, slot: _ScrollOffsetSlot) {
        self.content = content; self.axes = axes; self.showsIndicators = showsIndicators; self.slot = slot
    }
    override var children: [_Element] { [content] }
    override func guide(_ key: AlignmentKey, in size: CGSize) -> CGFloat? { nil }
    private var placed: (CGFloat, CGFloat) = (0, 0)
    override func paintsLike(_ other: _Element) -> Bool {
        guard let o = other as? _ScrollElement else { return false }
        return o.axes == axes && o.showsIndicators == showsIndicators && o.contentSize.width == contentSize.width
            && o.contentSize.height == contentSize.height && o.placed == placed
            && o.hiddenScrollers == hiddenScrollers && o.margins == margins && o.clips == clips
    }
    override func ink(_ below: CGRect) -> CGRect {
        let own = _rect(0, 0, frame.size.width, frame.size.height)
        return clips ? own : CGRectUnion(own, below)
    }

    private func contentProposal(_ width: CGFloat?, _ height: CGFloat?) -> _Proposal {
        let m = margins.content
        return _Proposal(width: axes.contains(.horizontal) ? nil : width.map { max(0, $0 - m.leading - m.trailing) },
                         height: axes.contains(.vertical) ? nil : height.map { max(0, $0 - m.top - m.bottom) })
    }
    /// The content's size with the margins around it.
    private func withMargins(_ s: CGSize) -> CGSize {
        CGSize(width: s.width + margins.content.leading + margins.content.trailing, height: s.height + margins.content.top + margins.content.bottom)
    }
    private static func finite(_ value: CGFloat?) -> CGFloat? {
        guard let value = value, value.isFinite else { return nil }
        return value
    }
    override func sizeThatFits(_ p: _Proposal) -> CGSize {
        let c = withMargins(content.sizeThatFits(contentProposal(Self.finite(p.width), Self.finite(p.height))))
        // A scroll view takes the space it is offered; offered nothing (or everything), it is as large as its content.
        return CGSize(width: Self.finite(p.width) ?? c.width, height: Self.finite(p.height) ?? c.height)
    }
    override func place(in rect: CGRect) {
        frame = rect
        let w = rect.size.width, h = rect.size.height
        let inner = content.sizeThatFits(contentProposal(w, h))
        contentSize = withMargins(inner)
        slot.x = axes.contains(.horizontal) ? min(max(0, slot.x), max(0, contentSize.width - w)) : 0
        slot.y = axes.contains(.vertical) ? min(max(0, slot.y), max(0, contentSize.height - h)) : 0
        // Content smaller than the scroll view sits at the top (leading) edge along a scrolling axis and is centred across.
        let x = axes.contains(.horizontal) ? -slot.x : (w - contentSize.width) / 2
        let y = axes.contains(.vertical) ? -slot.y : (h - contentSize.height) / 2
        placed = (slot.x, slot.y)
        content.place(in: _rect(x + margins.content.leading, y + margins.content.top, inner.width, inner.height))
    }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        let bounds = _rect(0, 0, frame.size.width, frame.size.height)
        NSGraphicsContext.saveGraphicsState()
        if clips { NSBezierPath(rect: bounds).addClip() }
        dc.draw(content)
        NSGraphicsContext.restoreGraphicsState()
        guard showsIndicators else { return }
        // Scrollers in the overlay style of macOS: a slim knob along the trailing / bottom edge while content overflows.
        NSColor(white: _Appearance.isDarkNow ? 1 : 0, alpha: 0.3).setFill()
        let m = margins.scrollers
        if axes.contains(.vertical), !hiddenScrollers.contains(.vertical), contentSize.height > bounds.size.height + 0.5 {
            let track = max(0, bounds.size.height - m.top - m.bottom)
            let length = max(24, track * bounds.size.height / contentSize.height)
            let travel = track - length
            let y = travel * slot.y / max(1, contentSize.height - bounds.size.height)
            NSBezierPath(roundedRect: _rect(bounds.size.width - m.trailing - 8, m.top + y + 2, 5, length - 4), xRadius: 2.5, yRadius: 2.5).fill()
        }
        if axes.contains(.horizontal), !hiddenScrollers.contains(.horizontal), contentSize.width > bounds.size.width + 0.5 {
            let track = max(0, bounds.size.width - m.leading - m.trailing)
            let length = max(24, track * bounds.size.width / contentSize.width)
            let travel = track - length
            let x = travel * slot.x / max(1, contentSize.width - bounds.size.width)
            NSBezierPath(roundedRect: _rect(m.leading + x + 2, bounds.size.height - m.bottom - 8, length - 4, 5), xRadius: 2.5, yRadius: 2.5).fill()
        }
    }
    override func hit(_ point: CGPoint) -> _InteractiveElement? {
        _rect(0, 0, frame.size.width, frame.size.height)._contains(point) ? super.hit(point) : nil
    }
    override func visitPlaces(at point: CGPoint, _ body: (_Element, CGPoint) -> Void) {
        guard _rect(0, 0, frame.size.width, frame.size.height)._contains(point) else { return }
        super.visitPlaces(at: point, body)
    }
    func scroll(dx: CGFloat, dy: CGFloat) -> Bool {
        guard wheelEnabled else { return false }
        var moved = false
        if axes.contains(.vertical), dy != 0 {
            let next = min(max(0, slot.y - dy), max(0, contentSize.height - frame.size.height))
            if next != slot.y { slot.y = next; moved = true }
        }
        // A vertical wheel turns a horizontal-only scroll view, as in AppKit.
        let horizontal = axes == .horizontal && dx == 0 ? dy : dx
        if axes.contains(.horizontal), horizontal != 0 {
            let next = min(max(0, slot.x - horizontal), max(0, contentSize.width - frame.size.width))
            if next != slot.x { slot.x = next; moved = true }
        }
        return moved
    }
}

internal struct _ScrollMargins: Equatable { var content = EdgeInsets(), scrollers = EdgeInsets() }
internal enum _ScrollMarginsKey: EnvironmentKey { static var defaultValue: _ScrollMargins { _ScrollMargins() } }
internal enum _ScrollUnclippedKey: EnvironmentKey { static var defaultValue: Bool { false } }
internal enum _HiddenScrollersKey: EnvironmentKey { static var defaultValue: Axis.Set { [] } }

// MARK: - ScrollView

public struct ScrollView<Content: View>: View {
    public var content: Content
    public var axes: Axis.Set
    public var showsIndicators: Bool
    public init(_ axes: Axis.Set = .vertical, showsIndicators: Bool = true, @ViewBuilder content: () -> Content) {
        self.axes = axes
        self.showsIndicators = showsIndicators
        self.content = content()
    }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension ScrollView: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        var inner = ctx.child(0)
        inner.stackAxis = nil
        // Margins and an open edge are meant for this scroll view, not for the ones inside it.
        inner.env[_ScrollMarginsKey.self] = _ScrollMargins()
        inner.env[_ScrollUnclippedKey.self] = false
        let source = _installScrollSpace(&inner, axes)
        let content = _single(_resolveView(self.content, inner))
        let element = _ScrollElement(content, axes: axes, showsIndicators: showsIndicators,
                               slot: ctx.host.slot(ctx.path) { _ScrollOffsetSlot() })
        element.wheelEnabled = !ctx.env[_ScrollDisabledKey.self]
        element.hiddenScrollers = ctx.env[_HiddenScrollersKey.self]
        element.margins = ctx.env[_ScrollMarginsKey.self]
        element.clips = !ctx.env[_ScrollUnclippedKey.self]
        return [_NamedSpaceElement(element, source: source)]
    }
}

// MARK: - Lazy stacks

@frozen
public struct PinnedScrollableViews: OptionSet {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let sectionHeaders = PinnedScrollableViews(rawValue: 1 << 0)
    public static let sectionFooters = PinnedScrollableViews(rawValue: 1 << 1)
}

/// A stack that, like SwiftUI's lazy stacks, takes the whole width (height) it is offered across its axis.
internal final class _FillAcrossElement: _WrapperElement {
    let axis: Axis
    init(_ child: _Element, axis: Axis) { self.axis = axis; super.init(child) }
    override func sizeThatFits(_ p: _Proposal) -> CGSize {
        let s = child.sizeThatFits(p)
        if axis == .vertical, let w = p.width, w.isFinite { return CGSize(width: max(w, 0), height: s.height) }
        if axis == .horizontal, let h = p.height, h.isFinite { return CGSize(width: s.width, height: max(h, 0)) }
        return s
    }
}

internal func _pinnedViewsNote(_ pinned: PinnedScrollableViews) {
    if !pinned.isEmpty { _unsupported("pinned section headers and footers of lazy containers (they scroll with the content)") }
}

public struct LazyVStack<Content: View>: View {
    internal var alignment: HorizontalAlignment
    internal var spacing: CGFloat?
    internal var pinnedViews: PinnedScrollableViews
    internal var content: Content
    public init(alignment: HorizontalAlignment = .center, spacing: CGFloat? = nil, pinnedViews: PinnedScrollableViews = .init(),
                @ViewBuilder content: () -> Content) {
        self.alignment = alignment; self.spacing = spacing; self.pinnedViews = pinnedViews; self.content = content()
    }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension LazyVStack: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        _pinnedViewsNote(pinnedViews)
        var inner = ctx.child(0)
        inner.stackAxis = .vertical
        let stack = _StackElement(children: _resolveView(content, inner), axis: .vertical, spacing: spacing,
                                  key: alignment.key)
        return [_FillAcrossElement(stack, axis: .vertical)]
    }
}

public struct LazyHStack<Content: View>: View {
    internal var alignment: VerticalAlignment
    internal var spacing: CGFloat?
    internal var pinnedViews: PinnedScrollableViews
    internal var content: Content
    public init(alignment: VerticalAlignment = .center, spacing: CGFloat? = nil, pinnedViews: PinnedScrollableViews = .init(),
                @ViewBuilder content: () -> Content) {
        self.alignment = alignment; self.spacing = spacing; self.pinnedViews = pinnedViews; self.content = content()
    }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension LazyHStack: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        _pinnedViewsNote(pinnedViews)
        var inner = ctx.child(0)
        inner.stackAxis = .horizontal
        let stack = _StackElement(children: _resolveView(content, inner), axis: .horizontal, spacing: spacing,
                                  key: alignment.key)
        return [_FillAcrossElement(stack, axis: .horizontal)]
    }
}

// MARK: - Grids

public struct GridItem {
    public enum Size {
        case fixed(CGFloat)
        case flexible(minimum: CGFloat = 10, maximum: CGFloat = .infinity)
        case adaptive(minimum: CGFloat, maximum: CGFloat = .infinity)
    }
    public var size: GridItem.Size
    public var spacing: CGFloat?
    public var alignment: Alignment?
    public init(_ size: GridItem.Size = .flexible(), spacing: CGFloat? = nil, alignment: Alignment? = nil) {
        self.size = size; self.spacing = spacing; self.alignment = alignment
    }
}

/// One resolved column: its width, the gap after it and how cells sit in it.
internal struct _GridColumn {
    var width: CGFloat
    var spacing: CGFloat
    var alignment: Alignment?
}

/// SwiftUI's column sizing: fixed columns keep their width, adaptive items become as many columns of at least their
/// minimum width as fit, and the flexible ones share what is left within their bounds.
internal func _gridColumns(_ items: [GridItem], width available: CGFloat?) -> [_GridColumn] {
    enum Kind { case fixed(CGFloat), flexible(CGFloat, CGFloat) }
    let defaultSpacing: CGFloat = 8
    var columns: [(Kind, CGFloat, Alignment?)] = []
    // Width taken by everything that is not adaptive, so the adaptive items know their room.
    var reserved: CGFloat = 0
    var adaptiveCount = 0
    for item in items {
        switch item.size {
        case .fixed(let w): reserved += w
        case .flexible(let lo, _): reserved += lo
        case .adaptive: adaptiveCount += 1
        }
        reserved += item.spacing ?? defaultSpacing
    }
    for item in items {
        let spacing = item.spacing ?? defaultSpacing
        switch item.size {
        case .fixed(let w): columns.append((.fixed(w), spacing, item.alignment))
        case .flexible(let lo, let hi): columns.append((.flexible(lo, hi), spacing, item.alignment))
        case .adaptive(let lo, let hi):
            var count = 1
            if let available = available, available.isFinite, adaptiveCount > 0 {
                let room = max(0, available - reserved + spacing) / CGFloat(adaptiveCount)
                count = max(1, Int((room + spacing) / max(1, lo + spacing)))
            }
            for _ in 0..<count { columns.append((.flexible(lo, hi), spacing, item.alignment)) }
        }
    }
    guard !columns.isEmpty else { return [] }
    var widths = [CGFloat](repeating: 0, count: columns.count)
    var gaps: CGFloat = 0
    for i in 0..<(columns.count - 1) { gaps += columns[i].1 }
    var flexible: [Int] = []
    var remaining = (available.flatMap { $0.isFinite ? $0 : nil } ?? 0) - gaps
    for (i, column) in columns.enumerated() {
        switch column.0 {
        case .fixed(let w): widths[i] = w; remaining -= w
        case .flexible(let lo, _): widths[i] = lo; flexible.append(i)
        }
    }
    if let available = available, available.isFinite {
        // Share out, clamping to each column's bounds; columns that hit a bound leave the rest to the others.
        var open = flexible
        var room = max(0, remaining)
        while !open.isEmpty {
            let share = room / CGFloat(open.count)
            var settled: [Int] = []
            for i in open {
                if case .flexible(let lo, let hi) = columns[i].0 {
                    if share < lo { widths[i] = lo; settled.append(i) } else if share > hi { widths[i] = hi; settled.append(i) }
                }
            }
            if settled.isEmpty {
                for i in open { widths[i] = share }
                break
            }
            for i in settled { room -= widths[i] }
            room = max(0, room)
            open.removeAll { settled.contains($0) }
        }
    }
    return columns.enumerated().map { i, column in _GridColumn(width: widths[i], spacing: column.1, alignment: column.2) }
}

internal final class _GridElement: _Element {
    let items: [_Element]
    let columnItems: [GridItem]
    let alignment: HorizontalAlignment
    let rowSpacing: CGFloat
    init(items: [_Element], columns: [GridItem], alignment: HorizontalAlignment, spacing: CGFloat?) {
        self.items = items; self.columnItems = columns; self.alignment = alignment; self.rowSpacing = spacing ?? 8
    }
    override var children: [_Element] { items }

    private func measure(_ width: CGFloat?) -> (columns: [_GridColumn], rows: [CGFloat], width: CGFloat) {
        let columns = _gridColumns(columnItems, width: width)
        guard !columns.isEmpty else { return ([], [], 0) }
        var rows: [CGFloat] = []
        var index = 0
        while index < items.count {
            var height: CGFloat = 0
            for c in 0..<columns.count where index + c < items.count {
                height = max(height, items[index + c].sizeThatFits(_Proposal(width: columns[c].width, height: nil)).height)
            }
            rows.append(height)
            index += columns.count
        }
        var total: CGFloat = 0
        for (i, column) in columns.enumerated() { total += column.width + (i < columns.count - 1 ? column.spacing : 0) }
        return (columns, rows, total)
    }
    override func sizeThatFits(_ p: _Proposal) -> CGSize {
        let width = p.width.flatMap { $0.isFinite ? $0 : nil }
        let m = measure(width)
        let height = m.rows.reduce(0, +) + rowSpacing * CGFloat(max(0, m.rows.count - 1))
        return CGSize(width: width ?? m.width, height: height)
    }
    override func place(in rect: CGRect) {
        frame = rect
        let m = measure(rect.size.width)
        guard !m.columns.isEmpty else { return }
        var x0 = (rect.size.width - m.width) * alignment.key._fraction
        if x0 < 0 { x0 = 0 }
        var y: CGFloat = 0
        var index = 0
        for height in m.rows {
            var x = x0
            for column in m.columns {
                guard index < items.count else { break }
                let item = items[index]
                let s = item.sizeThatFits(_Proposal(width: column.width, height: height))
                let cellAlignment = column.alignment ?? Alignment(horizontal: alignment, vertical: .center)
                let cell = cellAlignment._place(CGSize(width: min(s.width, column.width), height: min(s.height, height)),
                                                in: CGSize(width: column.width, height: height))
                item.place(in: _rect(x + cell.origin.x, y + cell.origin.y, cell.size.width, cell.size.height))
                x += column.width + column.spacing
                index += 1
            }
            y += height + rowSpacing
        }
    }
}

public struct LazyVGrid<Content: View>: View {
    internal var columns: [GridItem]
    internal var alignment: HorizontalAlignment
    internal var spacing: CGFloat?
    internal var pinnedViews: PinnedScrollableViews
    internal var content: Content
    public init(columns: [GridItem], alignment: HorizontalAlignment = .center, spacing: CGFloat? = nil,
                pinnedViews: PinnedScrollableViews = .init(), @ViewBuilder content: () -> Content) {
        self.columns = columns; self.alignment = alignment; self.spacing = spacing; self.pinnedViews = pinnedViews
        self.content = content()
    }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension LazyVGrid: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        _pinnedViewsNote(pinnedViews)
        var inner = ctx.child(0)
        inner.stackAxis = nil
        return [_GridElement(items: _resolveView(content, inner), columns: columns, alignment: alignment, spacing: spacing)]
    }
}

internal enum _ScrollDisabledKey: EnvironmentKey { static var defaultValue: Bool { false } }

internal struct _DisableScroll: ViewModifier, _PrimitiveModifier {
    typealias Body = Never
    let disabled: Bool
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        var inner = ctx
        if disabled { inner.env[_ScrollDisabledKey.self] = true }
        return content(inner)
    }
}

private protocol _Viewport: AnyObject {
    var geometry: ScrollGeometry { get }
    func request(_ position: ScrollPosition)
}

private extension ScrollPosition {
    // The container clamps the target against its measured extent during placement.
    var targetX: CGFloat? {
        if edge == .leading { return 0 }
        if edge == .trailing { return .greatestFiniteMagnitude }
        return x
    }
    var targetY: CGFloat? {
        if edge == .top { return 0 }
        if edge == .bottom { return .greatestFiniteMagnitude }
        return y
    }
}

extension _ScrollElement: _Viewport {
    fileprivate var geometry: ScrollGeometry {
        ScrollGeometry(contentOffset: CGPoint(x: slot.x, y: slot.y), contentSize: contentSize,
                       contentInsets: EdgeInsets(), containerSize: frame.size)
    }
    fileprivate func request(_ position: ScrollPosition) {
        if let x = position.targetX, x.isFinite { slot.x = x }
        if let y = position.targetY, y.isFinite { slot.y = y }
    }
}

extension _ListElement: _Viewport {
    fileprivate var geometry: ScrollGeometry {
        ScrollGeometry(contentOffset: CGPoint(x: 0, y: slot.offset),
                       contentSize: CGSize(width: frame.size.width, height: contentHeight),
                       contentInsets: EdgeInsets(), containerSize: frame.size)
    }
    fileprivate func request(_ position: ScrollPosition) {
        if let y = position.targetY, y.isFinite { slot.offset = y }
    }
}

private func _viewport(_ element: _Element) -> _Viewport? {
    if let target = element as? _Viewport { return target }
    for child in element.children {
        if let target = _viewport(child) { return target }
    }
    return nil
}

private final class _PositionHistory {
    var command: ScrollPosition?
    var previous: ScrollGeometry?
}

private final class _ScrollBindingElement: _WrapperElement {
    let history: _PositionHistory
    let binding: Binding<ScrollPosition>
    init(_ child: _Element, history: _PositionHistory, binding: Binding<ScrollPosition>) {
        self.history = history; self.binding = binding
        super.init(child)
    }
    override func place(in rect: CGRect) {
        if let target = _viewport(child) {
            let input = binding.wrappedValue
            if history.command != input {
                history.command = input
                history.previous = nil
                target.request(input)
            }
        }
        super.place(in: rect)
    }
    override func positionPlatformViews(_ origin: CGPoint, _ host: _Host) {
        super.positionPlatformViews(origin, host)
        guard let target = _viewport(child) else { return }
        let current = target.geometry
        let prior = history.previous
        history.previous = current
        guard let old = prior, old.contentOffset != current.contentOffset,
              old.contentSize == current.contentSize, old.containerSize == current.containerSize,
              let expected = history.command else { return }
        var result = expected
        result.scrollTo(point: current.contentOffset)
        let output = result
        history.command = output
        host.afterPlacement.append { [binding] in
            if binding.wrappedValue == expected { binding.wrappedValue = output }
        }
    }
}

internal struct _ScrollBindingModifier: ViewModifier, _PrimitiveModifier {
    typealias Body = Never
    let binding: Binding<ScrollPosition>
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let history = ctx.host.slot(ctx.path.appending(-723)) { _PositionHistory() }
        return _together(content(ctx)) { _ScrollBindingElement($0, history: history, binding: binding) }
    }
}

internal struct _ScrollMeasure<T: Equatable>: ViewModifier, _PrimitiveModifier {
    typealias Body = Never
    let transform: (ScrollGeometry) -> T
    let action: (T, T) -> Void
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let last = ctx.host.slot(ctx.path.appending(-724)) { _LastMeasurement<T>() }
        return _together(content(ctx)) { child in _MeasureElement<T>(child) { _, _, host in
            if let target = _viewport(child) { last.publish(transform(target.geometry), host, action) }
        } }
    }
}

// MARK: - The wheel

/// R563: how the wheel and the fingers on a touchpad move the content of scroll views and lists: the same way and by the same distance as
/// NSScrollView of this AppKit (r533/appkit/NSScrollView.m, with its settings). A step of a wheel is a number of lines, not of points, and
/// eases to its place; fingers move the content with them, and it coasts when they leave. All steps are whole pixels.
internal final class _WheelMotion {
    private static func setting(_ name: String, _ fallback: Double) -> Double {
        let value = Double(ProcessInfo.processInfo.environment["DARLING_APPKIT_SCROLL_" + name] ?? "") ?? fallback
        return value.isFinite && value >= 0 ? value : fallback
    }
    private static let touchpadGain = setting("TOUCHPAD_GAIN", 5.25), touchpadAccel = setting("TOUCHPAD_ACCEL", 1)
    private static let wheelGain = setting("WHEEL_GAIN", 2.1), wheelAccel = setting("WHEEL_ACCEL", 1)
    private static let wheelTau = max(0.005, setting("WHEEL_TAU_MS", 55) / 1000), coastTau = max(0.01, setting("MOMENTUM_TAU_MS", 450) / 1000)
    private static let pointsPerNotch = 30.0 // (3 lines of 10 points)

    private let move: (CGPoint, CGFloat, CGFloat) -> Bool
    private var point = _zeroPoint
    private var pixel = 1.0
    private var restX = 0.0, restY = 0.0     // what is still to go
    private var speedX = 0.0, speedY = 0.0   // while coasting, in points per second
    private var samples: [(time: Double, x: Double, y: Double)] = []
    private var streak = 0.0, last = 0.0, tick = 0.0
    private var timer: Timer?
    init(_ move: @escaping (CGPoint, CGFloat, CGFloat) -> Bool) { self.move = move }
    deinit { timer?.invalidate() }

    /// Takes one event; false when there is nothing here that it could move.
    func turn(_ event: NSEvent, at point: CGPoint, pixel: CGFloat) -> Bool {
        self.point = point
        self.pixel = Double(pixel)
        let now = CFAbsoluteTimeGetCurrent()
        let dx = Double(event.scrollingDeltaX), dy = Double(event.scrollingDeltaY)
        guard event.hasPreciseScrollingDeltas else {
            if speedX != 0 || speedY != 0 { stop() }
            samples = []
            streak = now - last < 0.15 ? min(streak + 1, 5) : 0
            last = now
            let step = Self.pointsPerNotch * Self.wheelGain * (1 + Self.wheelAccel * 0.4 * streak)
            restX += dx * step
            restY += dy * step
            if timer != nil { return true }
            tick = now
            guard advance(1 / 120.0 / Self.wheelTau) else { stop(); return false }
            start()
            return true
        }
        if event.wheelPhase == 8 { // the fingers left: the speed of their last 100 ms goes on
            let recent = samples.filter { now - $0.time <= 0.1 }
            samples = []
            let span = max(now - (recent.first?.time ?? now), 0.03)
            speedX = recent.reduce(0) { $0 + $1.x } / span
            speedY = recent.reduce(0) { $0 + $1.y } / span
            if (speedX * speedX + speedY * speedY).squareRoot() > 60 { tick = now; start() } else { stop() }
            return true
        }
        stop(keepingRest: true)
        if event.wheelPhase == 16 || (dx == 0 && dy == 0) { samples = []; restX = 0; restY = 0; return true }
        let speed = (dx * dx + dy * dy).squareRoot() / max(now - last, 0.008)
        last = now
        let factor = Self.touchpadGain * (1 + Self.touchpadAccel * min(speed / 1500, 1))
        if samples.count == 8 { samples.removeFirst() }
        samples.append((now, dx * factor, dy * factor))
        restX += dx * factor
        restY += dy * factor
        if abs(restX) < self.pixel && abs(restY) < self.pixel { return true }
        if advance(.infinity) { return true }
        restX = 0; restY = 0
        return false
    }

    /// Moves by a part of what is still to go, in whole pixels and at least one; false when nothing moved.
    private func advance(_ time: Double) -> Bool {
        let part = 1 - exp(-time)
        func take(_ rest: inout Double) -> Double {
            guard abs(rest) >= pixel * 0.5 else { return 0 }
            var step = (rest * part / pixel).rounded() * pixel
            if step == 0 { step = rest < 0 ? -pixel : pixel }
            rest -= step
            return step
        }
        let x = take(&restX), y = take(&restY)
        return (x != 0 || y != 0) && move(point, CGFloat(x), CGFloat(y))
    }
    private func start() {
        guard timer == nil else { return }
        let next = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] timer in
            if let self = self { self.step() } else { timer.invalidate() }
        }
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }
    private func step() {
        let now = CFAbsoluteTimeGetCurrent(), dt = max(0, now - tick)
        tick = now
        guard speedX != 0 || speedY != 0 else {
            if !advance(dt / Self.wheelTau) || (abs(restX) < pixel * 0.5 && abs(restY) < pixel * 0.5) { stop() }
            return
        }
        let keep = exp(-dt / Self.coastTau)
        restX += speedX * Self.coastTau * (1 - keep)
        restY += speedY * Self.coastTau * (1 - keep)
        speedX *= keep
        speedY *= keep
        if abs(restX) >= pixel * 0.5 || abs(restY) >= pixel * 0.5, !advance(.infinity) { stop(); return }
        if (speedX * speedX + speedY * speedY).squareRoot() < 15 { stop() }
    }
    private func stop(keepingRest: Bool = false) {
        timer?.invalidate()
        timer = nil
        speedX = 0; speedY = 0
        if !keepingRest { restX = 0; restY = 0 }
    }
}
