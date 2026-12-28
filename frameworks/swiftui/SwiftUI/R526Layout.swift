// LogicBridge SwiftUI — R526Layout.swift
// R526: stack layouts as Layout values, AnyLayout, layout values, grid cell modifiers and the grid itself,
// subview collections (Group(subviews:)), EquatableView, environmental modifiers and small effect types.
import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import AppKit
import DeveloperToolsSupport   // PreviewLayout (R527: defined there, mangled in SwiftUI)

// MARK: - Stack layouts as Layout values

/// Lays the subviews out with this module's stack algorithm (the one HStack/VStack use) and places them in `bounds`.
internal func _stackLayout(axis: Axis, spacing: CGFloat?, cross: AlignmentKey, proposal: ProposedViewSize, subviews: LayoutSubviews,
                           place bounds: CGRect?) -> CGSize {
    let items = subviews.map { $0.element }
    let stack = _StackElement(children: items, axis: axis, spacing: spacing, key: cross)
    let p = _Proposal(width: proposal.width, height: proposal.height)
    guard let bounds = bounds else { return stack.sizeThatFits(p) }
    stack.place(in: _rect(0, 0, bounds.size.width, bounds.size.height))
    for (index, subview) in subviews.enumerated() {
        let f = items[index].frame
        subview.place(at: CGPoint(x: bounds.origin.x + f.origin.x, y: bounds.origin.y + f.origin.y), anchor: .topLeading,
                      proposal: ProposedViewSize(width: f.size.width, height: f.size.height))
    }
    return bounds.size
}

@frozen
public struct HStackLayout: Layout {
    public var alignment: VerticalAlignment
    public var spacing: CGFloat?
    @inlinable public init(alignment: VerticalAlignment = .center, spacing: CGFloat? = nil) {
        self.alignment = alignment
        self.spacing = spacing
    }
    public static var layoutProperties: LayoutProperties {
        var properties = LayoutProperties()
        properties.stackOrientation = .horizontal
        return properties
    }
    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        _stackLayout(axis: .horizontal, spacing: spacing, cross: alignment.key, proposal: proposal, subviews: subviews, place: nil)
    }
    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = _stackLayout(axis: .horizontal, spacing: spacing, cross: alignment.key, proposal: proposal, subviews: subviews, place: bounds)
    }
    public typealias AnimatableData = EmptyAnimatableData
    public typealias Cache = ()
}

@frozen
public struct VStackLayout: Layout {
    public var alignment: HorizontalAlignment
    public var spacing: CGFloat?
    @inlinable public init(alignment: HorizontalAlignment = .center, spacing: CGFloat? = nil) {
        self.alignment = alignment
        self.spacing = spacing
    }
    public static var layoutProperties: LayoutProperties {
        var properties = LayoutProperties()
        properties.stackOrientation = .vertical
        return properties
    }
    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        _stackLayout(axis: .vertical, spacing: spacing, cross: alignment.key, proposal: proposal, subviews: subviews, place: nil)
    }
    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = _stackLayout(axis: .vertical, spacing: spacing, cross: alignment.key, proposal: proposal, subviews: subviews, place: bounds)
    }
    public typealias AnimatableData = EmptyAnimatableData
    public typealias Cache = ()
}

// MARK: - AnyLayout

@usableFromInline
internal class _AnyLayoutBoxBase {
    func isSame(as other: _AnyLayoutBoxBase) -> Bool { self === other }
    func sizeThatFits(_ proposal: ProposedViewSize, _ subviews: LayoutSubviews) -> CGSize { _zeroSize }
    func place(_ bounds: CGRect, _ proposal: ProposedViewSize, _ subviews: LayoutSubviews) {}
    func spacing(_ subviews: LayoutSubviews) -> ViewSpacing { ViewSpacing() }
    var properties: LayoutProperties { LayoutProperties() }
}
extension AnyLayout: _Comparable {
    static func _same(_ a: UnsafeRawPointer, _ b: UnsafeRawPointer) -> Bool {
        a.assumingMemoryBound(to: AnyLayout.self).pointee.storage.isSame(as: b.assumingMemoryBound(to: AnyLayout.self).pointee.storage)
    }
}
internal final class _AnyLayoutBox<L: Layout>: _AnyLayoutBoxBase {
    override func isSame(as other: _AnyLayoutBoxBase) -> Bool { (other as? _AnyLayoutBox<L>).map { _Same.value(layout, $0.layout) } ?? false }
    let layout: L
    init(_ layout: L) { self.layout = layout }
    override func sizeThatFits(_ proposal: ProposedViewSize, _ subviews: LayoutSubviews) -> CGSize {
        var cache = layout.makeCache(subviews: subviews)
        return layout.sizeThatFits(proposal: proposal, subviews: subviews, cache: &cache)
    }
    override func place(_ bounds: CGRect, _ proposal: ProposedViewSize, _ subviews: LayoutSubviews) {
        var cache = layout.makeCache(subviews: subviews)
        layout.placeSubviews(in: bounds, proposal: proposal, subviews: subviews, cache: &cache)
    }
    override func spacing(_ subviews: LayoutSubviews) -> ViewSpacing {
        var cache = layout.makeCache(subviews: subviews)
        return layout.spacing(subviews: subviews, cache: &cache)
    }
    override var properties: LayoutProperties { L.layoutProperties }
}

@frozen
public struct AnyLayout: Layout {
    @usableFromInline internal var storage: _AnyLayoutBoxBase
    public init<L: Layout>(_ layout: L) {
        if let any = layout as? AnyLayout { storage = any.storage } else { storage = _AnyLayoutBox(layout) }
    }
    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        storage.sizeThatFits(proposal, subviews)
    }
    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        storage.place(bounds, proposal, subviews)
    }
    public func spacing(subviews: Subviews, cache: inout ()) -> ViewSpacing { storage.spacing(subviews) }
    public typealias AnimatableData = EmptyAnimatableData
    public typealias Cache = ()
}

// MARK: - Layout values

@frozen
public struct _LayoutTrait<K: LayoutValueKey>: _ViewTraitKey {
    public static var defaultValue: K.Value { K.defaultValue }
}
extension LayoutSubview {
    public subscript<K: LayoutValueKey>(key: K.Type) -> K.Value {
        if let value = element.traits[ObjectIdentifier(_LayoutTrait<K>.self)] as? K.Value { return value }
        if let value = element.traits[ObjectIdentifier(_LayoutValueTraitKey<K>.self)] as? K.Value { return value }
        return K.defaultValue
    }
}
extension LayoutSubviews {
    public subscript<S: Sequence>(indices: S) -> LayoutSubviews where S.Element == Int {
        let picked = indices.map { storage[$0] }
        return LayoutSubviews(storage: picked, range: 0..<picked.count)
    }
}

// MARK: - Grid

internal enum _GridColumnsTrait {}
internal enum _GridAlignmentTrait {}
internal enum _GridUnsizedTrait {}
internal let _gridColumnsTraitID = ObjectIdentifier(_GridColumnsTrait.self)
internal let _gridAlignmentTraitID = ObjectIdentifier(_GridAlignmentTrait.self)
internal let _gridUnsizedTraitID = ObjectIdentifier(_GridUnsizedTrait.self)

/// `gridCellColumns(_:)`: the cell spans this many columns. Stored as Logic's inline code writes it (Int + tag byte).
@frozen
public struct _GridCellSizeModifier: ViewModifier {
    @usableFromInline internal var columns: Int?
    @inlinable internal init(columns: Int?) { self.columns = columns }
    public typealias Body = Never
}
extension _GridCellSizeModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let elements = content(ctx)
        let span = max(1, columns ?? 1)
        for element in elements { element.traits[_gridColumnsTraitID] = span }
        return elements
    }
}

/// `gridColumnAlignment(_:)`: the horizontal alignment of every cell of this cell's column.
@frozen
public struct _GridAlignmentModifier: ViewModifier {
    @usableFromInline internal var alignment: HorizontalAlignment
    @inlinable internal init(alignment: HorizontalAlignment) { self.alignment = alignment }
    public typealias Body = Never
}
extension _GridAlignmentModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let elements = content(ctx)
        for element in elements { element.traits[_gridAlignmentTraitID] = alignment }
        return elements
    }
}

/// `gridCellUnsizedAxes(_:)`: the cell takes the size the grid gives it on these axes instead of asking for one.
@frozen
public struct _GridUnsizedAxesModifier: ViewModifier {
    @usableFromInline internal var axes: Axis.Set
    @inlinable internal init(axes: Axis.Set) { self.axes = axes }
    public typealias Body = Never
}
extension _GridUnsizedAxesModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let elements = content(ctx)
        for element in elements { element.traits[_gridUnsizedTraitID] = axes }
        return elements
    }
}

extension View {
    @inlinable public func gridColumnAlignment(_ guide: HorizontalAlignment) -> some View { modifier(_GridAlignmentModifier(alignment: guide)) }
    @inlinable public func gridCellUnsizedAxes(_ axes: Axis.Set) -> some View { modifier(_GridUnsizedAxesModifier(axes: axes)) }
}

/// The cells of one GridRow. Outside a Grid it lays its cells out as an HStack.
internal final class _GridRowElement: _Element {
    let cells: [_Element]
    let alignment: VerticalAlignment?
    let fallback: _StackElement
    init(cells: [_Element], alignment: VerticalAlignment?, spacing: CGFloat?) {
        self.cells = cells
        self.alignment = alignment
        fallback = _StackElement(children: cells, axis: .horizontal, spacing: spacing, key: (alignment ?? .center).key)
    }
    override var children: [_Element] { cells }
    var inGrid = false
    override func sizeThatFits(_ p: _Proposal) -> CGSize { fallback.sizeThatFits(p) }
    override func place(in rect: CGRect) {
        frame = rect
        if !inGrid {
            fallback.place(in: _rect(0, 0, rect.size.width, rect.size.height))
        }
    }
}

/// SwiftUI's Grid: columns as wide as their widest cell, rows as tall as their tallest cell, spanning and unsized cells.
internal final class _GridLayoutElement: _Element {
    let rows: [_Element]
    let alignment: Alignment
    let hSpacing: CGFloat
    let vSpacing: CGFloat
    init(rows: [_Element], alignment: Alignment, hSpacing: CGFloat?, vSpacing: CGFloat?) {
        self.rows = rows
        self.alignment = alignment
        self.hSpacing = hSpacing ?? 8
        self.vSpacing = vSpacing ?? 8
        super.init()
        for row in rows { (_core(row) as? _GridRowElement)?.inGrid = true }
    }
    override var children: [_Element] { rows }

    private struct Cell { let element: _Element; let row: Int; let column: Int; let span: Int; let unsized: Axis.Set }
    private func cells() -> (cells: [Cell], columns: Int) {
        var result: [Cell] = []
        var columns = 0
        for (r, row) in rows.enumerated() {
            guard let gridRow = _core(row) as? _GridRowElement else { continue }
            var c = 0
            for cell in gridRow.cells {
                let span = max(1, cell.traits[_gridColumnsTraitID] as? Int ?? 1)
                result.append(Cell(element: cell, row: r, column: c, span: span, unsized: cell.traits[_gridUnsizedTraitID] as? Axis.Set ?? []))
                c += span
            }
            columns = max(columns, c)
        }
        return (result, columns)
    }
    private func columnWidths(_ p: _Proposal, _ cells: [Cell], _ count: Int) -> [CGFloat] {
        guard count > 0 else { return [] }
        var widths = [CGFloat](repeating: 0, count: count)
        var flexible = [Bool](repeating: false, count: count)
        let ideal = _Proposal.unspecified
        let wide = _Proposal(width: .infinity, height: nil)
        for cell in cells where cell.span == 1 && !cell.unsized.contains(.horizontal) {
            let w = cell.element.sizeThatFits(ideal).width
            if w.isFinite { widths[cell.column] = max(widths[cell.column], w) }
            let big = cell.element.sizeThatFits(wide).width
            if !big.isFinite || big > w + 0.5 { flexible[cell.column] = true }
        }
        for cell in cells where cell.span > 1 && !cell.unsized.contains(.horizontal) {
            let w = cell.element.sizeThatFits(ideal).width
            let end = min(count, cell.column + cell.span)
            let current = widths[cell.column..<end].reduce(0, +) + hSpacing * CGFloat(end - cell.column - 1)
            if w.isFinite && w > current {
                let extra = (w - current) / CGFloat(end - cell.column)
                for c in cell.column..<end { widths[c] += extra }
            }
        }
        let total = widths.reduce(0, +) + hSpacing * CGFloat(count - 1)
        if let available = p.width, available.isFinite {
            if available > total {
                let flex = flexible.filter { $0 }.count
                if flex > 0 {
                    let extra = (available - total) / CGFloat(flex)
                    for c in 0..<count where flexible[c] { widths[c] += extra }
                }
            } else if available < total {
                // Take the shortfall from the flexible columns first, then from all columns in proportion.
                var short = total - available
                let flexTotal = (0..<count).filter { flexible[$0] }.reduce(CGFloat(0)) { $0 + widths[$1] }
                if flexTotal > 0 {
                    let cut = min(short, flexTotal)
                    for c in 0..<count where flexible[c] { widths[c] -= cut * widths[c] / flexTotal }
                    short -= cut
                }
                let all = widths.reduce(0, +)
                if short > 0 && all > 0 { for c in 0..<count { widths[c] = max(0, widths[c] - short * widths[c] / all) } }
            }
        }
        return widths
    }
    private func layout(_ p: _Proposal) -> (widths: [CGFloat], heights: [CGFloat], width: CGFloat, cells: [Cell]) {
        let (cells, count) = self.cells()
        let widths = columnWidths(p, cells, count)
        var width = widths.reduce(0, +) + hSpacing * CGFloat(max(0, count - 1))
        func spanWidth(_ cell: Cell) -> CGFloat {
            let end = min(count, cell.column + cell.span)
            return widths[cell.column..<end].reduce(0, +) + hSpacing * CGFloat(max(0, end - cell.column - 1))
        }
        var heights = [CGFloat](repeating: 0, count: rows.count)
        for cell in cells where !cell.unsized.contains(.vertical) {
            let h = cell.element.sizeThatFits(_Proposal(width: spanWidth(cell), height: nil)).height
            if h.isFinite { heights[cell.row] = max(heights[cell.row], h) }
        }
        for (r, row) in rows.enumerated() where !(_core(row) is _GridRowElement) {
            // A view that is not a GridRow is a row of its own across the grid.
            let s = row.sizeThatFits(_Proposal(width: count > 0 ? width : p.width, height: nil))
            heights[r] = s.height.isFinite ? s.height : 0
            if count == 0 { width = max(width, s.width.isFinite ? s.width : 0) }
        }
        // R562: rows that can be taller or lower share the height that is offered, as in a VStack: the least flexible first, each is offered an equal part
        // of what is left. (Spacers between the rows of the Session Player's "Details" stayed at their smallest height.)
        if let available = p.height, available.isFinite, !rows.isEmpty {
            func height(_ r: Int, _ offer: CGFloat) -> CGFloat {
                guard _core(rows[r]) is _GridRowElement else {
                    return rows[r].sizeThatFits(_Proposal(width: count > 0 ? width : p.width, height: offer)).height
                }
                return cells.reduce(CGFloat(0)) { most, cell in
                    guard cell.row == r, !cell.unsized.contains(.vertical) else { return most }
                    return max(most, cell.element.sizeThatFits(_Proposal(width: spanWidth(cell), height: offer)).height)
                }
            }
            let give = rows.indices.map { height($0, .infinity) - height($0, 0) }.map { $0.isNaN ? 0 : $0 }
            var left = available - vSpacing * CGFloat(rows.count - 1), count = rows.count
            for r in rows.indices.sorted(by: { give[$0] < give[$1] }) {
                if give[r] > 0.5 {
                    let h = height(r, max(0, left / CGFloat(count)))
                    if h.isFinite { heights[r] = h }
                }
                left -= heights[r]
                count -= 1
            }
        }
        return (widths, heights, width, cells)
    }
    override func sizeThatFits(_ p: _Proposal) -> CGSize {
        let l = layout(p)
        let height = l.heights.reduce(0, +) + vSpacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: l.width, height: height)
    }
    override func place(in rect: CGRect) {
        frame = rect
        let l = layout(_Proposal(rect.size))
        let count = l.widths.count
        var xs = [CGFloat](repeating: 0, count: count)
        var x: CGFloat = 0
        for c in 0..<count { xs[c] = x; x += l.widths[c] + hSpacing }
        var ys = [CGFloat](repeating: 0, count: rows.count)
        var y: CGFloat = 0
        for r in 0..<rows.count { ys[r] = y; y += l.heights[r] + vSpacing }
        var columnAlignment = [HorizontalAlignment?](repeating: nil, count: count)
        for cell in l.cells {
            // gridColumnAlignment on a cell sets its column; on a GridRow it applies to the columns of all its cells.
            let own = cell.element.traits[_gridAlignmentTraitID] as? HorizontalAlignment
            let row = rows[cell.row].traits[_gridAlignmentTraitID] as? HorizontalAlignment
            if let a = own ?? row { columnAlignment[cell.column] = a }
        }
        for (r, row) in rows.enumerated() {
            if let gridRow = _core(row) as? _GridRowElement {
                gridRow.place(in: _rect(0, ys[r], l.width, l.heights[r]))
            } else {
                let s = row.sizeThatFits(_Proposal(width: l.width, height: l.heights[r]))
                let w = min(s.width.isFinite ? s.width : l.width, max(l.width, 0))
                row.place(in: _rect((l.width - w) * alignment.horizontal.key._fraction, ys[r], w, l.heights[r]))
            }
        }
        for cell in l.cells {
            let end = min(count, cell.column + cell.span)
            let cellWidth = l.widths[cell.column..<end].reduce(0, +) + hSpacing * CGFloat(max(0, end - cell.column - 1))
            let cellHeight = l.heights[cell.row]
            var size = cell.element.sizeThatFits(_Proposal(width: cellWidth, height: cellHeight))
            if cell.unsized.contains(.horizontal) || !size.width.isFinite { size.width = cellWidth }
            if cell.unsized.contains(.vertical) || !size.height.isFinite { size.height = cellHeight }
            size.width = min(size.width, cellWidth)
            size.height = min(size.height, cellHeight)
            let h = (cell.span == 1 ? columnAlignment[cell.column] : nil) ?? alignment.horizontal
            let rowAlignment = (_core(rows[cell.row]) as? _GridRowElement)?.alignment ?? alignment.vertical
            // Cells are placed in the row element's coordinate space (the row spans the grid's width).
            cell.element.place(in: _rect(xs[cell.column] + (cellWidth - size.width) * h.key._fraction,
                                         (cellHeight - size.height) * rowAlignment.key._fraction, size.width, size.height))
        }
    }
}

internal struct _GridRowSpacingKey: EnvironmentKey {
    static var defaultValue: CGFloat? { nil }
}

// MARK: - Subview collections

public struct Subview: View, Identifiable {
    internal let node: _Element
    public let id: AnyHashable
    public var body: Never { _primitiveBody(Self.self) }
    public typealias Body = Never
    public typealias ID = AnyHashable
}
extension Subview: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { [node] }
}

public struct SubviewsCollection: RandomAccessCollection {
    internal let items: [Subview]
    internal init(_ nodes: [_Element]) {
        items = nodes.enumerated().map { index, node in
            Subview(node: node, id: node.traits[_idTraitID] as? AnyHashable ?? AnyHashable(index))
        }
    }
    public typealias Element = Subview
    public typealias Index = Int
    public typealias Indices = Range<Int>
    public var startIndex: Int { items.startIndex }
    public var endIndex: Int { items.endIndex }
    public subscript(index: Int) -> Subview { items[index] }
}
extension SubviewsCollection: View, _PrimitiveView {
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
    func _resolve(_ ctx: _Context) -> [_Element] { items.map { $0.node } }
}

public struct GroupElementsOfContent<Subviews: View, Content: View>: View {
    internal var subviews: Subviews
    internal var transform: (SubviewsCollection) -> Content
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension GroupElementsOfContent: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        var inner = ctx.child(0)
        inner.stackAxis = nil
        let nodes = _resolveView(subviews, inner)
        var outer = ctx.child(1)
        outer.stackAxis = ctx.stackAxis
        return _resolveView(transform(SubviewsCollection(nodes)), outer)
    }
}
extension Group {
    public init<Base: View, Result: View>(subviews view: Base, @ViewBuilder transform: @escaping (SubviewsCollection) -> Result)
        where Content == GroupElementsOfContent<Base, Result> {
        self.init(content: { GroupElementsOfContent(subviews: view, transform: transform) })
    }
}

// MARK: - EquatableView, _AnimationView

@frozen
public struct EquatableView<Content: View & Equatable>: View {
    public var content: Content
    @inlinable public init(content: Content) { self.content = content }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension EquatableView: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { _resolveView(content, ctx.child(0)) }
}
extension View where Self: Equatable {
    @inlinable public func equatable() -> EquatableView<Self> { EquatableView(content: self) }
}

@frozen
public struct _AnimationView<Content: View & Equatable>: View {
    public var content: Content
    public var animation: Animation?
    @inlinable public init(content: Content, animation: Animation?) {
        self.content = content
        self.animation = animation
    }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension _AnimationView: _PrimitiveView {
    // State changes apply at once in this runtime: the view is shown with its current value.
    func _resolve(_ ctx: _Context) -> [_Element] { _resolveView(content, ctx.child(0)) }
}

// MARK: - 3D rotation, saturation

/// Draws the child through the affine part of a 3D rotation's perspective projection: a rotation about z is exact;
/// a rotation about x or y foreshortens the child along the other axis (cos of the angle) about the anchor.
internal final class _Rotation3DElement: _WrapperElement {
    let effect: _Rotation3DEffect
    init(_ child: _Element, _ effect: _Rotation3DEffect) { self.effect = effect; super.init(child) }
    override func ink(_ below: CGRect) -> CGRect { _wider(innerMap.box(below), 1) }
    override var innerMap: _Map { let m = matrix; return _Map(a: m.a, b: m.b, c: m.c, d: m.d, x: m.tx, y: m.ty) }
    private var matrix: CGAffineTransform {
        let (x, y, z) = effect.axis
        let length = (x * x + y * y + z * z).squareRoot()
        guard length > 0 else { return CGAffineTransformIdentity }
        let ux = x / length, uy = y / length, uz = z / length
        let theta = CGFloat(effect.angle.radians)
        let c = cos(theta), s = sin(theta), t = 1 - c
        // Rows of the 3x3 rotation matrix; the projection onto the screen plane keeps the upper-left 2x2 block.
        let m00 = t * ux * ux + c, m01 = t * ux * uy - s * uz
        let m10 = t * ux * uy + s * uz, m11 = t * uy * uy + c
        let px = frame.size.width * effect.anchor.x, py = frame.size.height * effect.anchor.y
        var m = CGAffineTransform(a: m00, b: m10, c: m01, d: m11, tx: 0, ty: 0)
        m.tx = px - (m00 * px + m01 * py)
        m.ty = py - (m10 * px + m11 * py)
        return m
    }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        let m = matrix
        let det = m.a * m.d - m.b * m.c
        if abs(det) < 1e-6 { return }
        NSGraphicsContext.saveGraphicsState()
        let t = NSAffineTransform()
        t.transformStruct = NSAffineTransformStruct(m11: m.a, m12: m.b, m21: m.c, m22: m.d, tX: m.tx, tY: m.ty)
        t.concat()
        super.draw(dc)
        NSGraphicsContext.restoreGraphicsState()
    }
    override func hit(_ point: CGPoint) -> _InteractiveElement? {
        let m = matrix
        let det = m.a * m.d - m.b * m.c
        if abs(det) < 1e-6 { return nil }
        let x = point.x - m.tx, y = point.y - m.ty
        return super.hit(CGPoint(x: (m.d * x - m.c * y) / det, y: (-m.b * x + m.a * y) / det))
    }
}

@frozen
public struct _Rotation3DEffect: ViewModifier, Equatable {
    public var angle: Angle
    public var axis: (x: CGFloat, y: CGFloat, z: CGFloat)
    public var anchor: UnitPoint
    public var anchorZ: CGFloat
    public var perspective: CGFloat
    @inlinable public init(angle: Angle, axis: (x: CGFloat, y: CGFloat, z: CGFloat), anchor: UnitPoint = .center, anchorZ: CGFloat = 0, perspective: CGFloat = 1) {
        self.angle = angle
        self.axis = axis
        self.anchor = anchor
        self.anchorZ = anchorZ
        self.perspective = perspective
    }
    public typealias Body = Never
    public static func == (a: _Rotation3DEffect, b: _Rotation3DEffect) -> Bool {
        a.angle == b.angle && a.axis.x == b.axis.x && a.axis.y == b.axis.y && a.axis.z == b.axis.z && a.anchor == b.anchor
            && a.anchorZ == b.anchorZ && a.perspective == b.perspective
    }
}
extension _Rotation3DEffect: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        if perspective != 0 && angle.radians != 0 && (axis.x != 0 || axis.y != 0) {
            _unsupported("perspective of rotation3DEffect (drawn with an affine foreshortening)")
        }
        return content(ctx).map { _Rotation3DElement($0, self) }
    }
}
extension View {
    @inlinable public func rotation3DEffect(_ angle: Angle, axis: (x: CGFloat, y: CGFloat, z: CGFloat), anchor: UnitPoint = .center,
                                           anchorZ: CGFloat = 0, perspective: CGFloat = 1) -> some View {
        modifier(_Rotation3DEffect(angle: angle, axis: axis, anchor: anchor, anchorZ: anchorZ, perspective: perspective))
    }
}

@_silgen_name("NSCurrentGraphicsPort")
private func _lbCurrentGraphicsPort() -> Unmanaged<CGContext>?
internal func _currentPort() -> CGContext? { _lbCurrentGraphicsPort()?.takeUnretainedValue() }

@frozen
public struct _SaturationEffect: ViewModifier, Equatable {
    public var amount: Double
    @inlinable public init(amount: Double) { self.amount = amount }
    public typealias Body = Never
}
extension _SaturationEffect: _PrimitiveModifier {
    // The installed CoreGraphics maps blend modes to a small set of composite operations (no non-separable
    // saturation blend), so a desaturation pass would draw a gray veil instead. The content keeps its colours.
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        if amount < 0.999 { _unsupported("saturation(\(amount)) (the content is drawn with its own saturation)") }
        return content(ctx)
    }
}
extension View {
    @inlinable public func saturation(_ amount: Double) -> some View { modifier(_SaturationEffect(amount: amount)) }
}

// MARK: - Environmental modifiers

public protocol EnvironmentalModifier: ViewModifier where Body == Never {
    associatedtype ResolvedModifier: ViewModifier
    func resolve(in environment: EnvironmentValues) -> ResolvedModifier
    static var _requiresMainThread: Bool { get }
    static var _tracksEnvironmentDependencies: Bool { get }
}
extension EnvironmentalModifier {
    public static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs, body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        _ViewOutputs()
    }
    public static func _makeViewList(modifier: _GraphValue<Self>, inputs: _ViewListInputs, body: @escaping (_Graph, _ViewListInputs) -> _ViewListOutputs) -> _ViewListOutputs {
        _ViewListOutputs()
    }
    public static var _requiresMainThread: Bool { true }
    public static var _tracksEnvironmentDependencies: Bool { true }
    /// Resolves the modifier in the environment of the place it is used, then applies the resolved modifier.
    internal func _lbResolveEnvironmental(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        var copy = self
        _installDynamicProperties(&copy, ctx)
        return _resolveModifier(copy.resolve(in: ctx.env), content: content, ctx.child(2))
    }
}
internal func _lbEnvironmental<M: ViewModifier>(_ modifier: M, content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element]? {
    guard let environmental = modifier as? any EnvironmentalModifier else { return nil }
    return environmental._lbResolveEnvironmental(content: content, ctx)
}

// MARK: - Preview traits, accessibility technologies, legibility

@available(macOS 14.0, *)
public struct PreviewLayoutTraitKey: _ViewTraitKey {
    public static var defaultValue: PreviewLayout { .device }
}
public struct PreviewDisplayNameTraitKey: _ViewTraitKey {
    public static var defaultValue: String? { nil }
}

public struct AccessibilityTechnologies: SetAlgebra, Sendable {
    internal var bits: Int
    public init() { bits = 0 }
    internal init(bits: Int) { self.bits = bits }
    public static var voiceOver: AccessibilityTechnologies { AccessibilityTechnologies(bits: 1) }
    public static var switchControl: AccessibilityTechnologies { AccessibilityTechnologies(bits: 2) }
    public func union(_ other: AccessibilityTechnologies) -> AccessibilityTechnologies { AccessibilityTechnologies(bits: bits | other.bits) }
    public func intersection(_ other: AccessibilityTechnologies) -> AccessibilityTechnologies { AccessibilityTechnologies(bits: bits & other.bits) }
    public func symmetricDifference(_ other: AccessibilityTechnologies) -> AccessibilityTechnologies { AccessibilityTechnologies(bits: bits ^ other.bits) }
    public func contains(_ member: AccessibilityTechnologies) -> Bool { bits & member.bits == member.bits }
    @discardableResult public mutating func insert(_ newMember: AccessibilityTechnologies) -> (inserted: Bool, memberAfterInsert: AccessibilityTechnologies) {
        let had = contains(newMember)
        bits |= newMember.bits
        return (!had, newMember)
    }
    @discardableResult public mutating func remove(_ member: AccessibilityTechnologies) -> AccessibilityTechnologies? {
        let had = contains(member)
        bits &= ~member.bits
        return had ? member : nil
    }
    @discardableResult public mutating func update(with newMember: AccessibilityTechnologies) -> AccessibilityTechnologies? {
        let had = contains(newMember)
        bits |= newMember.bits
        return had ? newMember : nil
    }
    public mutating func formUnion(_ other: AccessibilityTechnologies) { bits |= other.bits }
    public mutating func formIntersection(_ other: AccessibilityTechnologies) { bits &= other.bits }
    public mutating func formSymmetricDifference(_ other: AccessibilityTechnologies) { bits ^= other.bits }
    public static func == (a: AccessibilityTechnologies, b: AccessibilityTechnologies) -> Bool { a.bits == b.bits }
}

public enum LegibilityWeight: Hashable, Sendable {
    case regular
    case bold
}
internal struct _LegibilityWeightKey: EnvironmentKey {
    static var defaultValue: LegibilityWeight? { .regular }
}
extension EnvironmentValues {
    public var legibilityWeight: LegibilityWeight? {
        get { self[_LegibilityWeightKey.self] }
        set { self[_LegibilityWeightKey.self] = newValue }
    }
}
