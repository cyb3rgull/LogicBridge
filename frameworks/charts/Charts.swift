// LogicBridge: Charts, the part of Apple's Swift Charts that applications here use (names and signatures from the public interface), written on the
// public SwiftUI. A chart is a list of marks, one scale for each axis and the marks of the axes; its layout puts the labels of the axes beside the
// plot. Not there: kinds of marks besides points, categories, dates, legends, scrolling.
import SwiftUI
import Foundation
import CoreGraphics

// MARK: - Values

public protocol Plottable {
    /// The value on a scale of numbers.
    var _number: Double { get }
    init?(_number: Double)
}
extension Double: Plottable { public var _number: Double { self }; public init?(_number: Double) { self = _number } }
extension Float: Plottable { public var _number: Double { Double(self) }; public init?(_number: Double) { self = Float(_number) } }
extension CGFloat: Plottable { public var _number: Double { Double(self) }; public init?(_number: Double) { self = CGFloat(_number) } }
extension Int: Plottable { public var _number: Double { Double(self) }; public init?(_number: Double) { guard let n = Int(exactly: _number.rounded()) else { return nil }; self = n } }

public struct PlottableValue<Value: Plottable> {
    internal var label: LocalizedStringKey
    internal var value: Value
    public static func value(_ labelKey: LocalizedStringKey, _ value: Value) -> PlottableValue<Value> { PlottableValue(label: labelKey, value: value) }
}

public struct ScaleType: Hashable {
    internal var kind: Int
    public static var linear: ScaleType { ScaleType(kind: 0) }
    public static var log: ScaleType { ScaleType(kind: 1) }
}
public protocol ScaleDomain { var _ends: (Double, Double)? { get } }
extension ClosedRange: ScaleDomain where Bound: Plottable { public var _ends: (Double, Double)? { (lowerBound._number, upperBound._number) } }

internal struct _Scale: Equatable {
    var low = 0.0, high = 1.0
    var type = ScaleType.linear
    /// The place of a value between the ends, which are 0 and 1.
    func place(_ value: Double) -> CGFloat? {
        var v = value, a = low, b = high
        if type == .log { guard v > 0, a > 0, b > 0 else { return nil }; v = Foundation.log(v); a = Foundation.log(a); b = Foundation.log(b) }
        guard v.isFinite, b != a else { return nil }
        return CGFloat((v - a) / (b - a))
    }
}

// MARK: - Marks

public struct _MarkStyle {
    internal var opacity = 1.0
    internal var foreground: AnyShapeStyle?
}
public struct _Mark {
    internal var x: Double, y: Double
    internal var style: _MarkStyle
}
public protocol ChartContent {
    func _marks(_ style: _MarkStyle) -> [_Mark]
}
@resultBuilder public struct ChartContentBuilder {
    @_alwaysEmitIntoClient public static func buildExpression<Content: ChartContent>(_ content: Content) -> Content { content }
    @_alwaysEmitIntoClient public static func buildBlock<Content: ChartContent>(_ content: Content) -> Content { content }
    @_alwaysEmitIntoClient public static func buildBlock<each Content: ChartContent>(_ content: repeat each Content) -> BuilderTuple<repeat each Content> { BuilderTuple(value: (repeat each content)) }
    @_alwaysEmitIntoClient public static func buildIf<Content: ChartContent>(_ content: Content?) -> Content? { content }
}
/// What a builder makes of several parts, in the order they were written.
@frozen public struct BuilderTuple<each T> {
    @usableFromInline internal var value: (repeat each T)
    @_alwaysEmitIntoClient internal init(value: (repeat each T)) { self.value = value }
}
extension BuilderTuple: ChartContent where repeat each T: ChartContent {
    public func _marks(_ style: _MarkStyle) -> [_Mark] { var all: [_Mark] = []; repeat all += (each value)._marks(style); return all }
}
extension Optional: ChartContent where Wrapped: ChartContent {
    public func _marks(_ style: _MarkStyle) -> [_Mark] { self?._marks(style) ?? [] }
}
extension ForEach: ChartContent where Content: ChartContent {
    public func _marks(_ style: _MarkStyle) -> [_Mark] { data.flatMap { content($0)._marks(style) } }
}
public struct PointMark: ChartContent {
    internal var x: Double, y: Double
    public init<X: Plottable, Y: Plottable>(x: PlottableValue<X>, y: PlottableValue<Y>) { self.x = x.value._number; self.y = y.value._number }
    public func _marks(_ style: _MarkStyle) -> [_Mark] { [_Mark(x: x, y: y, style: style)] }
}
internal struct _StyledContent<Content: ChartContent>: ChartContent {
    var content: Content
    var change: (inout _MarkStyle) -> Void
    func _marks(_ style: _MarkStyle) -> [_Mark] { var inner = style; change(&inner); return content._marks(inner) }
}
extension ChartContent {
    public func opacity(_ opacity: Double) -> some ChartContent { _StyledContent(content: self) { $0.opacity *= opacity } }
    public func foregroundStyle<S: ShapeStyle>(_ style: S) -> some ChartContent { _StyledContent(content: self) { $0.foreground = AnyShapeStyle(style) } }
}

// MARK: - Axes

public struct AxisValue {
    public var index: Int
    public var count: Int
    internal var number: Double
    public func `as`<P: Plottable>(_ type: P.Type) -> P? { P(_number: number) }
}
public struct AxisMarkPreset { internal var kind = 0; public static var automatic: AxisMarkPreset { AxisMarkPreset() } }
public struct AxisMarkPosition: Equatable {
    internal var kind = 0
    public static var automatic: AxisMarkPosition { AxisMarkPosition(kind: 0) }
    public static var leading: AxisMarkPosition { AxisMarkPosition(kind: 1) }
    public static var trailing: AxisMarkPosition { AxisMarkPosition(kind: 2) }
    public static var top: AxisMarkPosition { AxisMarkPosition(kind: 3) }
    public static var bottom: AxisMarkPosition { AxisMarkPosition(kind: 4) }
}
public struct AxisValueLabelCollisionResolution { internal var kind = 0; public static var automatic: AxisValueLabelCollisionResolution { AxisValueLabelCollisionResolution() } }
public struct AxisValueLabelOrientation { internal var kind = 0; public static var automatic: AxisValueLabelOrientation { AxisValueLabelOrientation() } }

/// One line or label of an axis.
public struct _AxisPart {
    internal enum Kind { case line(StrokeStyle?), label(AnyView, anchor: UnitPoint?, horizontal: CGFloat?, vertical: CGFloat?) }
    internal var kind: Kind
    internal var foreground: AnyShapeStyle?
    internal var value = 0.0
    internal var position = AxisMarkPosition.automatic
}
public protocol AxisMark { var _parts: [_AxisPart] { get } }
public protocol AxisContent { var _axisParts: [_AxisPart] { get } }
@resultBuilder public struct AxisMarkBuilder {
    @_alwaysEmitIntoClient public static func buildExpression<Content: AxisMark>(_ content: Content) -> Content { content }
    @_alwaysEmitIntoClient public static func buildBlock<Content: AxisMark>(_ content: Content) -> Content { content }
    @_alwaysEmitIntoClient public static func buildBlock<each Content: AxisMark>(_ content: repeat each Content) -> BuilderTuple<repeat each Content> { BuilderTuple(value: (repeat each content)) }
    @_alwaysEmitIntoClient public static func buildIf<Content: AxisMark>(_ content: Content?) -> Content? { content }
}
@resultBuilder public struct AxisContentBuilder {
    @_alwaysEmitIntoClient public static func buildExpression<Content: AxisContent>(_ content: Content) -> Content { content }
    @_alwaysEmitIntoClient public static func buildBlock<Content: AxisContent>(_ content: Content) -> Content { content }
    @_alwaysEmitIntoClient public static func buildIf<Content: AxisContent>(_ content: Content?) -> Content? { content }
}
extension Optional: AxisMark where Wrapped: AxisMark { public var _parts: [_AxisPart] { self?._parts ?? [] } }
extension Optional: AxisContent where Wrapped: AxisContent { public var _axisParts: [_AxisPart] { self?._axisParts ?? [] } }
extension BuilderTuple: AxisMark where repeat each T: AxisMark {
    public var _parts: [_AxisPart] { var all: [_AxisPart] = []; repeat all += (each value)._parts; return all }
}
public struct AxisGridLine: AxisMark {
    internal var stroke: StrokeStyle?
    public init(centered: Bool? = nil, stroke: StrokeStyle? = nil) { self.stroke = stroke }
    public var _parts: [_AxisPart] { [_AxisPart(kind: .line(stroke))] }
}
public struct AxisValueLabel<Content: View>: AxisMark {
    internal var content: Content
    internal var anchor: UnitPoint?, horizontal: CGFloat?, vertical: CGFloat?
    public init(centered: Bool? = nil, anchor: UnitPoint? = nil, multiLabelAlignment: Alignment? = nil, collisionResolution: AxisValueLabelCollisionResolution = .automatic, offsetsMarks: Bool? = nil,
                orientation: AxisValueLabelOrientation = .automatic, horizontalSpacing: CGFloat? = nil, verticalSpacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.content = content(); self.anchor = anchor; horizontal = horizontalSpacing; vertical = verticalSpacing
    }
    public var _parts: [_AxisPart] { [_AxisPart(kind: .label(AnyView(content), anchor: anchor, horizontal: horizontal, vertical: vertical))] }
}
internal struct _StyledAxisMark<Content: AxisMark, S: ShapeStyle>: AxisMark {
    var content: Content
    var style: S
    var _parts: [_AxisPart] { content._parts.map { var part = $0; if part.foreground == nil { part.foreground = AnyShapeStyle(style) }; return part } }
}
extension AxisMark {
    public func foregroundStyle<S: ShapeStyle>(_ style: S) -> some AxisMark { _StyledAxisMark(content: self, style: style) }
}
public struct AxisMarks<Content: AxisMark>: AxisContent {
    internal var position: AxisMarkPosition
    internal var values: [Double]
    internal var content: (AxisValue) -> Content
    public init<Value: Plottable>(preset: AxisMarkPreset = .automatic, position: AxisMarkPosition = .automatic, values: [Value], @AxisMarkBuilder content: @escaping (AxisValue) -> Content) {
        self.position = position; self.values = values.map { $0._number }; self.content = content
    }
    public var _axisParts: [_AxisPart] {
        values.enumerated().flatMap { index, number in
            content(AxisValue(index: index, count: values.count, number: number))._parts.map { var part = $0; part.value = number; part.position = position; return part }
        }
    }
}

// MARK: - What the modifiers of a chart hand down to it

internal struct _ChartSettings {
    var xAxis: [_AxisPart]?, yAxis: [_AxisPart]?
    var xEnds: (Double, Double)?, yEnds: (Double, Double)?
    var xType: ScaleType?, yType: ScaleType?
    var plot: _ChartPlot?
}
private struct _ChartSettingsKey: EnvironmentKey { static var defaultValue: _ChartSettings { _ChartSettings() } }
extension EnvironmentValues { internal var _chart: _ChartSettings { get { self[_ChartSettingsKey.self] } set { self[_ChartSettingsKey.self] = newValue } } }

/// Where the plot of a chart lies and how its scales go: written by its layout, read through a proxy.
internal final class _ChartPlot: ObservableObject {
    var x = _Scale(), y = _Scale()
    var size = CGSize(width: 0, height: 0)
    /// What the content beside the chart was made for.
    var shown: (CGSize, _Scale, _Scale)?
    var told = false
    func changed() {
        guard let old = shown, !told, old.0 != size || old.1 != x || old.2 != y else { return }
        told = true
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.told = false
            if let old = self.shown, old.0 != self.size || old.1 != self.x || old.2 != self.y { self.objectWillChange.send() }
        }
    }
}
public struct ChartProxy {
    internal var plot: _ChartPlot
    public var plotAreaSize: CGSize { plot.size }
    public func position<P: Plottable>(forX value: P) -> CGFloat? { plot.x.place(value._number).map { $0 * plot.size.width } }
    public func position<P: Plottable>(forY value: P) -> CGFloat? { plot.y.place(value._number).map { (1 - $0) * plot.size.height } }
}

extension View {
    public func chartXAxis<Content: AxisContent>(@AxisContentBuilder content: () -> Content) -> some View { let parts = content()._axisParts; return transformEnvironment(\._chart) { $0.xAxis = parts } }
    public func chartYAxis<Content: AxisContent>(@AxisContentBuilder content: () -> Content) -> some View { let parts = content()._axisParts; return transformEnvironment(\._chart) { $0.yAxis = parts } }
    public func chartXScale<Domain: ScaleDomain>(domain: Domain, type: ScaleType? = nil) -> some View { transformEnvironment(\._chart) { $0.xEnds = domain._ends; $0.xType = type } }
    public func chartYScale<Domain: ScaleDomain>(domain: Domain, type: ScaleType? = nil) -> some View { transformEnvironment(\._chart) { $0.yEnds = domain._ends; $0.yType = type } }
    public func chartOverlay<V: View>(alignment: Alignment = .center, @ViewBuilder content: @escaping (ChartProxy) -> V) -> some View { _ChartOverlay(chart: self, alignment: alignment, content: content) }
}
internal struct _ChartOverlay<C: View, V: View>: View {
    var chart: C
    var alignment: Alignment
    var content: (ChartProxy) -> V
    @State private var plot = _ChartPlot()
    var body: some View {
        chart.transformEnvironment(\._chart) { $0.plot = plot }.overlay(alignment: alignment) { _ChartOverlayContent(plot: plot, alignment: alignment, content: content) }
    }
}
internal struct _ChartOverlayContent<V: View>: View {
    @ObservedObject var plot: _ChartPlot
    var alignment: Alignment
    var content: (ChartProxy) -> V
    var body: some View { GeometryReader { place in made().frame(width: place.size.width, height: place.size.height, alignment: alignment) } }
    private func made() -> V { plot.shown = (plot.size, plot.x, plot.y); return content(ChartProxy(plot: plot)) }
}

// MARK: - The chart

public struct Chart<Content: ChartContent>: View {
    internal var content: Content
    @Environment(\._chart) private var settings
    @State private var own = _ChartPlot()
    public init(@ChartContentBuilder content: () -> Content) { self.content = content() }
    public init<Data: RandomAccessCollection, ID: Hashable, C: ChartContent>(_ data: Data, id: KeyPath<Data.Element, ID>, @ChartContentBuilder content: @escaping (Data.Element) -> C) where Content == ForEach<Data, ID, C> {
        self.content = ForEach<Data, ID, C>._make(data, id: id, content: content)
    }
    public var body: some View {
        let marks = content._marks(_MarkStyle()), plot = settings.plot ?? own
        plot.x = _scale(settings.xEnds, settings.xType, marks.map { $0.x }); plot.y = _scale(settings.yEnds, settings.yType, marks.map { $0.y })
        let xParts = settings.xAxis ?? _automatic(plot.x), yParts = settings.yAxis ?? _automatic(plot.y)
        return _ChartLayout(plot: plot) {
            ForEach(Array(xParts.enumerated()), id: \.offset) { _part($0.element, plot.x, vertical: false) }
            ForEach(Array(yParts.enumerated()), id: \.offset) { _part($0.element, plot.y, vertical: true) }
            ForEach(Array(marks.enumerated()), id: \.offset) { _point($0.element, plot) }
        }
    }
    @ViewBuilder private func _part(_ part: _AxisPart, _ scale: _Scale, vertical: Bool) -> some View {
        if let at = scale.place(part.value) {
            switch part.kind {
            case .line(let stroke):
                let style = stroke ?? StrokeStyle(lineWidth: 1)
                _ChartLine(across: vertical).stroke(part.foreground ?? AnyShapeStyle(Color.gray.opacity(0.35)), style: style)
                    .layoutValue(key: _ChartPlaceKey.self, value: _ChartPlace(kind: vertical ? .rowLine : .columnLine, x: at, y: 1 - at, width: style.lineWidth))
            case .label(let view, let anchor, let horizontal, let space):
                view.foregroundStyle(part.foreground ?? AnyShapeStyle(Color.secondary)).font(.caption)
                    .layoutValue(key: _ChartPlaceKey.self, value: _ChartPlace(kind: vertical ? .rowLabel : .columnLabel, x: at, y: 1 - at, width: (vertical ? horizontal : space) ?? 4, before: part.position == .leading || part.position == .top, anchor: anchor))
            }
        }
    }
    @ViewBuilder private func _point(_ mark: _Mark, _ plot: _ChartPlot) -> some View {
        if mark.style.opacity > 0, let x = plot.x.place(mark.x), let y = plot.y.place(mark.y) {
            Circle().fill(mark.style.foreground ?? AnyShapeStyle(Color.accentColor)).opacity(mark.style.opacity)
                .layoutValue(key: _ChartPlaceKey.self, value: _ChartPlace(kind: .point, x: x, y: 1 - y, width: 6.4))
        }
    }
}
internal func _scale(_ ends: (Double, Double)?, _ type: ScaleType?, _ all: [Double]) -> _Scale {
    let kind = type ?? .linear, values = all.filter { $0.isFinite }
    if let ends = ends, ends.0.isFinite, ends.1.isFinite { return _Scale(low: ends.0, high: ends.1, type: kind) }
    guard let low = values.min(), let high = values.max() else { return _Scale(type: kind) }
    if kind == .log { return _Scale(low: low, high: high > low ? high : low * 10, type: kind) }
    let a = Swift.min(low, 0), b = Swift.max(high, 0)
    return _Scale(low: a, high: b > a ? b : a + 1, type: kind)
}
/// The marks of an axis nothing is said about: lines and numbers at round steps.
internal func _automatic(_ scale: _Scale) -> [_AxisPart] {
    var values: [Double] = []
    if scale.type == .log { var v = pow(10, Foundation.log10(scale.low).rounded(.up)); while v.isFinite, v > 0, v <= scale.high, values.count < 12 { values.append(v); v *= 10 } }
    else {
        let span = scale.high - scale.low, rough = span / 5; guard rough > 0, rough.isFinite else { return [] }
        let power = pow(10, Foundation.log10(rough).rounded(.down)), step = [1.0, 2, 5, 10].map { $0 * power }.first { $0 >= rough } ?? rough
        var v = (scale.low / step).rounded(.up) * step; while v <= scale.high + step * 1e-9, values.count < 24 { values.append(v); v += step }
    }
    return values.flatMap { v in
        [_AxisPart(kind: .line(nil), value: v), _AxisPart(kind: .label(AnyView(Text(v == v.rounded() && abs(v) < 1e15 ? "\(Int(v))" : "\(v)")), anchor: nil, horizontal: nil, vertical: nil), value: v)]
    }
}
internal struct _ChartLine: Shape {
    var across: Bool
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let o = rect.origin, w = rect.size.width, h = rect.size.height
        if across { path.move(to: CGPoint(x: o.x, y: o.y + h / 2)); path.addLine(to: CGPoint(x: o.x + w, y: o.y + h / 2)) }
        else { path.move(to: CGPoint(x: o.x + w / 2, y: o.y)); path.addLine(to: CGPoint(x: o.x + w / 2, y: o.y + h)) }
        return path
    }
}

internal struct _ChartPlace {
    enum Kind { case columnLine, rowLine, columnLabel, rowLabel, point }
    var kind = Kind.point
    /// The place in the plot, 0 to 1 from the left and from the top.
    var x: CGFloat = 0, y: CGFloat = 0
    /// Of a line or point; of a label the space to the plot.
    var width: CGFloat = 0
    var before = false
    var anchor: UnitPoint?
}
internal struct _ChartPlaceKey: LayoutValueKey { static var defaultValue: _ChartPlace { _ChartPlace() } }

/// The labels of the axes at the edges (rows on the right, columns below, unless said otherwise), the plot in what is left.
internal struct _ChartLayout: Layout {
    var plot: _ChartPlot
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { CGSize(width: proposal.width ?? 200, height: proposal.height ?? 150) }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var left: CGFloat = 0, right: CGFloat = 0, top: CGFloat = 0, bottom: CGFloat = 0
        for view in subviews {
            let place = view[_ChartPlaceKey.self]
            switch place.kind {
            case .rowLabel: let w = view.sizeThatFits(.unspecified).width + place.width; if place.before { left = max(left, w) } else { right = max(right, w) }
            case .columnLabel: let h = view.sizeThatFits(.unspecified).height + place.width; if place.before { top = max(top, h) } else { bottom = max(bottom, h) }
            default: break
            }
        }
        let x0 = bounds.origin.x + left, y0 = bounds.origin.y + top
        let w: CGFloat = max(0, bounds.size.width - left - right), h: CGFloat = max(0, bounds.size.height - top - bottom)
        let x1 = x0 + w, y1 = y0 + h
        plot.size = CGSize(width: w, height: h); plot.changed()
        for view in subviews {
            let place = view[_ChartPlaceKey.self], x: CGFloat = x0 + place.x * w, y: CGFloat = y0 + place.y * h
            var at = CGPoint(x: x, y: y), anchor = UnitPoint.center, size = ProposedViewSize.unspecified
            switch place.kind {
            case .columnLine: at = CGPoint(x: x, y: y0); anchor = .top; size = ProposedViewSize(width: place.width, height: h)
            case .rowLine: at = CGPoint(x: x0, y: y); anchor = .leading; size = ProposedViewSize(width: w, height: place.width)
            case .rowLabel: at = CGPoint(x: place.before ? x0 - place.width : x1 + place.width, y: y); anchor = place.anchor ?? (place.before ? .trailing : .leading)
            case .columnLabel: at = CGPoint(x: x, y: place.before ? y0 - place.width : y1 + place.width); anchor = place.anchor ?? (place.before ? .bottom : .top)
            case .point: size = ProposedViewSize(width: place.width, height: place.width)
            }
            view.place(at: at, anchor: anchor, proposal: size)
        }
    }
}
