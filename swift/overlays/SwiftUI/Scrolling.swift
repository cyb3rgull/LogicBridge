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
    private var contentSize = _zeroSize
    init(_ content: _Element, axes: Axis.Set, showsIndicators: Bool, slot: _ScrollOffsetSlot) {
        self.content = content; self.axes = axes; self.showsIndicators = showsIndicators; self.slot = slot
    }
    override var children: [_Element] { [content] }

    private func contentProposal(_ width: CGFloat?, _ height: CGFloat?) -> _Proposal {
        _Proposal(width: axes.contains(.horizontal) ? nil : width, height: axes.contains(.vertical) ? nil : height)
    }
    private static func finite(_ value: CGFloat?) -> CGFloat? {
        guard let value = value, value.isFinite else { return nil }
        return value
    }
    override func sizeThatFits(_ p: _Proposal) -> CGSize {
        let c = content.sizeThatFits(contentProposal(Self.finite(p.width), Self.finite(p.height)))
        // A scroll view takes the space it is offered; offered nothing (or everything), it is as large as its content.
        return CGSize(width: Self.finite(p.width) ?? c.width, height: Self.finite(p.height) ?? c.height)
    }
    override func place(in rect: CGRect) {
        frame = rect
        let w = rect.size.width, h = rect.size.height
        contentSize = content.sizeThatFits(contentProposal(w, h))
        slot.x = axes.contains(.horizontal) ? min(max(0, slot.x), max(0, contentSize.width - w)) : 0
        slot.y = axes.contains(.vertical) ? min(max(0, slot.y), max(0, contentSize.height - h)) : 0
        // Content smaller than the scroll view sits at the top (leading) edge along a scrolling axis and is centred across.
        let x = axes.contains(.horizontal) ? -slot.x : (w - contentSize.width) / 2
        let y = axes.contains(.vertical) ? -slot.y : (h - contentSize.height) / 2
        content.place(in: _rect(x, y, contentSize.width, contentSize.height))
    }
    override func draw(_ dc: _DrawContext) {
        let bounds = _rect(0, 0, frame.size.width, frame.size.height)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: bounds).addClip()
        dc.draw(content)
        NSGraphicsContext.restoreGraphicsState()
        guard showsIndicators else { return }
        // Scrollers in the overlay style of macOS: a slim knob along the trailing / bottom edge while content overflows.
        NSColor(white: _Appearance.isDarkNow ? 1 : 0, alpha: 0.3).setFill()
        if axes.contains(.vertical), contentSize.height > bounds.size.height + 0.5 {
            let length = max(24, bounds.size.height * bounds.size.height / contentSize.height)
            let travel = bounds.size.height - length
            let y = travel * slot.y / max(1, contentSize.height - bounds.size.height)
            NSBezierPath(roundedRect: _rect(bounds.size.width - 8, y + 2, 5, length - 4), xRadius: 2.5, yRadius: 2.5).fill()
        }
        if axes.contains(.horizontal), contentSize.width > bounds.size.width + 0.5 {
            let length = max(24, bounds.size.width * bounds.size.width / contentSize.width)
            let travel = bounds.size.width - length
            let x = travel * slot.x / max(1, contentSize.width - bounds.size.width)
            NSBezierPath(roundedRect: _rect(x + 2, bounds.size.height - 8, length - 4, 5), xRadius: 2.5, yRadius: 2.5).fill()
        }
    }
    override func hit(_ point: CGPoint) -> _InteractiveElement? {
        _rect(0, 0, frame.size.width, frame.size.height)._contains(point) ? super.hit(point) : nil
    }
    override func visit(at point: CGPoint, _ body: (_Element) -> Void) {
        guard _rect(0, 0, frame.size.width, frame.size.height)._contains(point) else { return }
        super.visit(at: point, body)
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
        let source = _installScrollSpace(&inner, axes)
        let content = _single(_resolveView(self.content, inner))
        let element = _ScrollElement(content, axes: axes, showsIndicators: showsIndicators,
                               slot: ctx.host.slot(ctx.path) { _ScrollOffsetSlot() })
        element.wheelEnabled = !ctx.env[_ScrollDisabledKey.self]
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
                                  crossAlignment: alignment.key._fraction)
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
                                  crossAlignment: alignment.key._fraction)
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
        return [_ScrollBindingElement(_single(content(ctx)), history: history, binding: binding)]
    }
}

internal struct _ScrollMeasure<T: Equatable>: ViewModifier, _PrimitiveModifier {
    typealias Body = Never
    let transform: (ScrollGeometry) -> T
    let action: (T, T) -> Void
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let last = ctx.host.slot(ctx.path.appending(-724)) { _LastMeasurement<T>() }
        let child = _single(content(ctx))
        return [_MeasureElement<T>(child) { _, _, host in
            if let target = _viewport(child) { last.publish(transform(target.geometry), host, action) }
        }]
    }
}
