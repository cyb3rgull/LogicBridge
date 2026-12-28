// LogicBridge SwiftUI — Containers.swift
// Label, GroupBox, identity, tags, List, TabView, ScrollViewReader.
import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import AppKit

// MARK: - Label

public struct Label<Title: View, Icon: View>: View {
    internal var title: Title
    internal var icon: Icon
    public init(@ViewBuilder title: () -> Title, @ViewBuilder icon: () -> Icon) {
        self.title = title()
        self.icon = icon()
    }
    public var body: some View { _StyledLabel(title: title, icon: icon) }
}
extension Label where Title == Text, Icon == Image {
    public init(_ titleKey: LocalizedStringKey, systemImage name: String) {
        self.init(title: { Text(titleKey) }, icon: { Image(systemName: name) })
    }
    public init<S: StringProtocol>(_ title: S, systemImage name: String) {
        self.init(title: { Text(title) }, icon: { Image(systemName: name) })
    }
}

// MARK: - GroupBox

public struct GroupBox<Label: View, Content: View>: View {
    internal var label: Label
    internal var content: Content
    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            label
            content
        }
        .padding(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10))
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(box: _NSColorProviderBox(NSColor.quaternaryLabelColor))))
    }
}
extension GroupBox where Label == EmptyView {
    public init(@ViewBuilder content: () -> Content) {
        label = EmptyView()
        self.content = content()
    }
}

// MARK: - Identity and tags

@usableFromInline
@frozen
internal struct IDView<Content: View, ID: Hashable>: View {
    @usableFromInline internal var content: Content
    @usableFromInline internal var id: ID
    @inlinable internal init(_ content: Content, id: ID) {
        self.content = content
        self.id = id
    }
    @usableFromInline internal typealias Body = Never
    @usableFromInline internal var body: Never { _primitiveBody(Self.self) }
}
internal let _idTraitID = ObjectIdentifier(_IDTraitMarker.self)
internal enum _IDTraitMarker {}
extension IDView: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        // State below an explicit identity is keyed by the identity, so it follows the view when siblings move.
        let elements = _resolveView(content, ctx.child(id.hashValue))
        for element in elements { element.traits[_idTraitID] = AnyHashable(id) }
        return elements
    }
}
extension View {
    @inlinable public func id<ID: Hashable>(_ id: ID) -> some View { IDView(self, id: id) }
}

internal let _tagTraitID = ObjectIdentifier(_TagTraitMarker.self)
internal enum _ForEachTraitMarker {}
internal let _forEachTraitID = ObjectIdentifier(_ForEachTraitMarker.self)
internal enum _TagTraitMarker {}
internal protocol _TagValue {
    var _anyTag: AnyHashable? { get }
}

@usableFromInline
internal struct TagValueTraitKey<V: Hashable>: _ViewTraitKey {
    @usableFromInline
    @frozen
    internal enum Value {
        case untagged
        case tagged(V)
    }
    @inlinable internal static var defaultValue: TagValueTraitKey<V>.Value { .untagged }
}
extension TagValueTraitKey.Value: _TagValue {
    var _anyTag: AnyHashable? {
        if case .tagged(let v) = self { return AnyHashable(v) }
        return nil
    }
}

// The layout of this modifier is not published by any open source; the two stored properties follow the
// parameters of `tag(_:includeOptional:)` that creates it. To be confirmed against a call site in a client.
@frozen
public struct _TagTraitWritingModifier<V: Hashable>: ViewModifier {
    public var tag: V
    public var includeOptional: Bool
    @inlinable public init(tag: V, includeOptional: Bool) {
        self.tag = tag
        self.includeOptional = includeOptional
    }
    public typealias Body = Never
}
extension _TagTraitWritingModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let elements = content(ctx)
        for element in elements { element.traits[_tagTraitID] = AnyHashable(tag) }
        return elements
    }
}
extension View {
    @inlinable public func tag<V: Hashable>(_ tag: V, includeOptional: Bool = true) -> some View {
        modifier(_TagTraitWritingModifier(tag: tag, includeOptional: includeOptional))
    }
}

/// Whether an element's tag stands for a selection value (a tag of type V also matches a selection of type V?).
internal func _tag<S: Hashable>(of element: _Element, matches selection: S) -> Bool {
    guard let tag = (element.traits[_tagTraitID] ?? element.traits[_forEachTraitID]) as? AnyHashable else { return false }
    if tag == AnyHashable(selection) { return true }
    if let typed = tag.base as? S { return typed == selection }
    return false
}
internal func _tagValue<S: Hashable>(of element: _Element, as type: S.Type) -> S? {
    guard let tag = (element.traits[_tagTraitID] ?? element.traits[_forEachTraitID]) as? AnyHashable else { return nil }
    return tag.base as? S
}

/// The text of the first Text inside an element (titles of menu items, tabs and options).
internal func _plainText(of element: _Element) -> String? {
    var found: String?
    element.walk { e in
        if found == nil, let text = e as? _TextElement { found = text.string.string }
    }
    return found
}

// MARK: - List

@usableFromInline
internal struct ListRowInsetsTraitKey: _ViewTraitKey {
    @inlinable internal static var defaultValue: EdgeInsets? { nil }
}
@usableFromInline
internal struct ListRowBackgroundTraitKey: _ViewTraitKey {
    @inlinable internal static var defaultValue: AnyView? { nil }
}
extension View {
    @inlinable public func listRowInsets(_ insets: EdgeInsets?) -> some View { _trait(ListRowInsetsTraitKey.self, insets) }
    @inlinable public func listRowBackground<V: View>(_ view: V?) -> some View {
        _trait(ListRowBackgroundTraitKey.self, view.map { AnyView($0) })
    }
}

public protocol ListStyle {}
public struct DefaultListStyle: ListStyle { public init() {} }
public struct PlainListStyle: ListStyle { public init() {} }
public struct InsetListStyle: ListStyle { public init() {} }
public struct SidebarListStyle: ListStyle { public init() {} }

internal struct _ListSettings {
    var plain = false
    var separators = true
}
/// R562: around a list for its rows, on a row for the line below it.
internal struct _RowSeparatorModifier: ViewModifier, _PrimitiveModifier {
    let hidden: Bool
    typealias Body = Never
    static let traitID = ObjectIdentifier(_RowSeparatorModifier.self)
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        var inner = ctx
        inner.env[_ListSettingsKey.self].separators = !hidden
        let elements = content(inner)
        for element in elements { element.traits[_RowSeparatorModifier.traitID] = hidden }
        return elements
    }
}
internal struct _AlternatingRowsKey: EnvironmentKey {
    static var defaultValue: Bool { false }
}
internal struct _ListSettingsKey: EnvironmentKey {
    static var defaultValue: _ListSettings { _ListSettings() }
}

internal final class _ListRowElement: _InteractiveElement {
    let child: _Element
    let insets: EdgeInsets
    let selected: Bool
    let separator: Bool
    let select: (() -> Void)?
    /// R532: the row's listRowBackground view (full row rectangle, behind selection and content).
    var background: _Element?
    /// R532: alternatingRowBackgrounds(.enabled) stripe for this row.
    var stripe = false
    init(_ child: _Element, path: _Path, insets: EdgeInsets, selected: Bool, separator: Bool, select: (() -> Void)?) {
        self.child = child; self.insets = insets; self.selected = selected; self.separator = separator; self.select = select
        super.init()
        self.path = path
    }
    override var children: [_Element] { background.map { [$0, child] } ?? [child] }
    override func paintsLike(_ other: _Element) -> Bool {
        guard let o = other as? _ListRowElement else { return false }
        return o.selected == selected && o.separator == separator && o.stripe == stripe && o.insets == insets && (o.background == nil) == (background == nil)
    }
    override func sizeThatFits(_ p: _Proposal) -> CGSize {
        let inner = child.sizeThatFits(_Proposal(width: p.width.map { max(0, $0 - insets.leading - insets.trailing) }, height: nil))
        return CGSize(width: p.width ?? (inner.width + insets.leading + insets.trailing), height: max(24, inner.height + insets.top + insets.bottom))
    }
    override func place(in rect: CGRect) {
        frame = rect
        let w = max(0, rect.size.width - insets.leading - insets.trailing)
        let s = child.sizeThatFits(_Proposal(width: w, height: nil))
        child.place(in: _rect(insets.leading, insets.top + max(0, (rect.size.height - insets.top - insets.bottom - s.height) / 2), min(s.width, w), s.height))
        background?.place(in: _rect(0, 0, rect.size.width, rect.size.height))
    }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        let bounds = _rect(0, 0, frame.size.width, frame.size.height)
        if let background = background {
            dc.draw(background)
        } else if stripe {
            (_Appearance.isDarkNow ? NSColor(white: 1, alpha: 0.05) : NSColor(white: 0, alpha: 0.04)).setFill()
            NSBezierPath(rect: bounds).fill()
        }
        if selected {
            NSColor.selectedContentBackgroundColor.setFill()
            NSBezierPath(roundedRect: _rect(4, 0, bounds.size.width - 8, bounds.size.height), xRadius: 5, yRadius: 5).fill()
        } else if separator {
            NSColor.separatorColor.setFill()
            NSBezierPath(rect: _rect(insets.leading, bounds.size.height - 1, bounds.size.width - insets.leading, 1)).fill()
        }
        dc.draw(child)
    }
    override func hit(_ point: CGPoint) -> _InteractiveElement? {
        if let inner = super.hit(point) { return inner }
        guard select != nil else { return nil }
        return _rect(0, 0, frame.size.width, frame.size.height)._contains(point) ? self : nil
    }
    override func mouseDown(_ host: _Host) { select?() }
}

/// A vertical run of rows that scrolls when the rows need more height than there is.
internal final class _ScrollSlot { var offset: CGFloat = 0 }
internal final class _ListElement: _Element {
    let rows: [_Element]
    let slot: _ScrollSlot
    var wheelEnabled = true
    var contentHeight: CGFloat = 0
    init(rows: [_Element], slot: _ScrollSlot) { self.rows = rows; self.slot = slot }
    override func paintsLike(_ other: _Element) -> Bool { other is _ListElement }   // clips its rows, no more
    override func ink(_ below: CGRect) -> CGRect { _rect(0, 0, frame.size.width, frame.size.height) }
    override var children: [_Element] { rows }
    override func guide(_ key: AlignmentKey, in size: CGSize) -> CGFloat? { nil }
    private func total(width: CGFloat?) -> CGSize {
        var w: CGFloat = 0, h: CGFloat = 0
        for row in rows {
            let s = row.sizeThatFits(_Proposal(width: width, height: nil))
            w = max(w, s.width); h += s.height
        }
        return CGSize(width: w, height: h)
    }
    override func sizeThatFits(_ p: _Proposal) -> CGSize {
        let natural = total(width: p.width)
        return CGSize(width: p.width ?? natural.width, height: p.height ?? natural.height)
    }
    override func place(in rect: CGRect) {
        frame = rect
        // Measure once per placement. The same heights determine the limit and the row frames.
        let proposal = _Proposal(width: rect.size.width, height: nil)
        let heights = rows.map { $0.sizeThatFits(proposal).height }
        contentHeight = heights.reduce(0, +)
        slot.offset = min(max(0, slot.offset), max(0, contentHeight - rect.size.height))
        var y = -slot.offset
        for (row, height) in zip(rows, heights) {
            row.place(in: _rect(0, y, rect.size.width, height))
            y += height
        }
    }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: _rect(0, 0, frame.size.width, frame.size.height)).addClip()
        for row in rows where row.frame._maxY > 0 && row.frame.origin.y < frame.size.height { dc.draw(row) }
        NSGraphicsContext.restoreGraphicsState()
    }
    override func hit(_ point: CGPoint) -> _InteractiveElement? {
        _rect(0, 0, frame.size.width, frame.size.height)._contains(point) ? super.hit(point) : nil
    }
    func scroll(by delta: CGFloat) -> Bool {
        guard wheelEnabled else { return false }
        let limit = max(0, contentHeight - frame.size.height)
        let next = min(max(0, slot.offset - delta), limit)
        if next == slot.offset { return false }
        slot.offset = next
        return true
    }
}

public struct List<SelectionValue: Hashable, Content: View>: View {
    internal var selection: Binding<Set<SelectionValue>>?
    internal var content: Content
    public init(selection: Binding<Set<SelectionValue>>?, @ViewBuilder content: () -> Content) {
        self.selection = selection
        self.content = content()
    }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension List where SelectionValue == Never {
    public init(@ViewBuilder content: () -> Content) {
        selection = nil
        self.content = content()
    }
}
extension List: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        let settings = ctx.env[_ListSettingsKey.self]
        var rowCtx = ctx.child(0)
        rowCtx.stackAxis = .vertical
        let source = _installScrollSpace(&rowCtx, .vertical)
        let items = _resolveView(content, rowCtx)
        let selection = self.selection
        let defaultInsets = _listDefaultRowInsets
        var rows: [_Element] = []
        for (index, item) in items.enumerated() {
            let insets = (item.traits[ObjectIdentifier(ListRowInsetsTraitKey.self)] as? EdgeInsets?).flatMap { $0 } ?? defaultInsets
            let tag = _tagValue(of: item, as: SelectionValue.self) ?? (item.traits[_idTraitID] as? AnyHashable)?.base as? SelectionValue
            var selected = false
            var select: (() -> Void)?
            if let selection = selection, let tag = tag {
                selected = selection.wrappedValue.contains(tag)
                select = { selection.wrappedValue = [tag] }
            }
            let row = _ListRowElement(item, path: ctx.path.appending(1).appending(index), insets: insets, selected: selected,
                                      separator: (item.traits[_RowSeparatorModifier.traitID] as? Bool).map { !$0 } ?? settings.separators && index < items.count - 1, select: select)
            // R532: listRowBackground (traits written by Logic's inlined listRowBackground) and alternating stripes.
            if let stored = item.traits[ObjectIdentifier(ListRowBackgroundTraitKey.self)] as? AnyView?, let view = stored {
                var backgroundCtx = ctx.child(2).child(index)
                backgroundCtx.stackAxis = nil
                let elements = _resolveView(view, backgroundCtx)
                if !elements.isEmpty { row.background = _single(elements) }
            }
            row.stripe = ctx.env[_AlternatingRowsKey.self] && index % 2 == 1
            rows.append(row)
        }
        let list = _ListElement(rows: rows, slot: ctx.host.slot(ctx.path) { _ScrollSlot() })
        list.wheelEnabled = !ctx.env[_ScrollDisabledKey.self]
        return [_NamedSpaceElement(list, source: source)]
    }
}

extension View {
    public func listStyle<S: ListStyle>(_ style: S) -> some View {
        modifier(_EnvironmentChange { $0[_ListSettingsKey.self].plain = S.self == PlainListStyle.self })
    }
    public func listRowSeparator(_ visibility: Visibility, edges: VerticalEdge.Set = .all) -> some View {
        modifier(_RowSeparatorModifier(hidden: visibility == .hidden))
    }
    public func scrollContentBackground(_ visibility: Visibility) -> some View {
        // Lists here draw no background of their own, so there is nothing to hide or show.
        modifier(EmptyModifier())
    }
}

// MARK: - Dynamic content

public protocol DynamicViewContent: View {
    associatedtype Data: Collection
    var data: Data { get }
}
extension ForEach: DynamicViewContent where Content: View {}
extension DynamicViewContent {
    public func onInsert(of supportedContentTypes: [String], perform action: @escaping (Int, [NSItemProvider]) -> Void) -> some DynamicViewContent {
        _unsupported("onInsert(of:perform:) (drag and drop into lists is not connected)")
        return self
    }
}

// MARK: - ScrollViewReader

public struct ScrollViewProxy {
    internal let host: _Host?
    public func scrollTo<ID: Hashable>(_ id: ID, anchor: UnitPoint? = nil) {
        guard let host = host, let root = host.root else { return }
        // Find the list that contains the element with this id and bring the element into view.
        let wanted = AnyHashable(id)
        root.walk { element in
            guard let list = element as? _ListElement else { return }
            for row in list.rows {
                var contains = false
                row.walk { if ($0.traits[_idTraitID] as? AnyHashable) == wanted { contains = true } }
                if contains {
                    let top = row.frame.origin.y + list.slot.offset
                    let fraction = anchor?.y ?? (top < list.slot.offset ? 0 : 1)
                    list.slot.offset = top - (list.frame.size.height - row.frame.size.height) * fraction
                    host.invalidate()
                }
            }
        }
    }
}

@frozen
public struct ScrollViewReader<Content: View>: View {
    public var content: (ScrollViewProxy) -> Content
    @inlinable public init(@ViewBuilder content: @escaping (ScrollViewProxy) -> Content) { self.content = content }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension ScrollViewReader: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { _resolveView(content(ScrollViewProxy(host: ctx.host)), ctx.child(0)) }
}

// MARK: - TabView

internal let _tabItemTraitID = ObjectIdentifier(_TabItemMarker.self)
internal enum _TabItemMarker {}

internal struct _TabItemModifier<Label: View>: ViewModifier, _PrimitiveModifier {
    let label: Label
    typealias Body = Never
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let elements = content(ctx)
        let label = _single(_resolveView(self.label, ctx.child(-2000)))
        for element in elements { element.traits[_tabItemTraitID] = label }
        return elements
    }
}
extension View {
    public func tabItem<V: View>(@ViewBuilder _ label: () -> V) -> some View { modifier(_TabItemModifier(label: label())) }
}

internal final class _TabButtonElement: _InteractiveElement {
    let label: _Element
    let selected: Bool
    let select: () -> Void
    init(label: _Element, path: _Path, selected: Bool, select: @escaping () -> Void) {
        self.label = label; self.selected = selected; self.select = select
        super.init()
        self.path = path
    }
    override var children: [_Element] { [label] }
    override func sizeThatFits(_ p: _Proposal) -> CGSize {
        let s = label.sizeThatFits(.unspecified)
        return CGSize(width: s.width + 20, height: max(22, s.height + 6))
    }
    override func place(in rect: CGRect) {
        frame = rect
        let s = label.sizeThatFits(.unspecified)
        label.place(in: _rect((rect.size.width - s.width) / 2, (rect.size.height - s.height) / 2, s.width, s.height))
    }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        if selected {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: _rect(0, 0, frame.size.width, frame.size.height), xRadius: 5, yRadius: 5).fill()
        }
        super.draw(dc)
    }
    override func hit(_ point: CGPoint) -> _InteractiveElement? {
        _rect(0, 0, frame.size.width, frame.size.height)._contains(point) ? self : nil
    }
    override func mouseDown(_ host: _Host) { select() }
}

internal final class _TabSlot { var index = 0 }

public struct TabView<SelectionValue: Hashable, Content: View>: View {
    internal var selection: Binding<SelectionValue>?
    internal var content: Content
    public init(selection: Binding<SelectionValue>?, @ViewBuilder content: () -> Content) {
        self.selection = selection
        self.content = content()
    }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension TabView where SelectionValue == Int {
    public init(@ViewBuilder content: () -> Content) {
        selection = nil
        self.content = content()
    }
}
extension TabView: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        let pages = _resolveView(content, ctx.child(0))
        if pages.isEmpty { return [] }
        let slot: _TabSlot = ctx.host.slot(ctx.path) { _TabSlot() }
        let host = ctx.host
        var current = min(slot.index, pages.count - 1)
        if let selection = selection, let index = pages.firstIndex(where: { _tag(of: $0, matches: selection.wrappedValue) }) {
            current = index
        }
        var buttons: [_Element] = []
        for (index, page) in pages.enumerated() {
            let label = page.traits[_tabItemTraitID] as? _Element ?? _TextElement(Text("Tab \(index + 1)")._attributed(ctx.env))
            let tag = _tagValue(of: page, as: SelectionValue.self)
            let selection = self.selection
            buttons.append(_TabButtonElement(label: label, path: ctx.path.appending(-10 - index), selected: index == current) {
                slot.index = index
                if let selection = selection, let tag = tag { selection.wrappedValue = tag }
                host.invalidate()
            })
        }
        let bar = _StackElement(children: buttons, axis: .horizontal, spacing: 2, crossAlignment: 0.5)
        return [_StackElement(children: [bar, pages[current]], axis: .vertical, spacing: 8, crossAlignment: 0.5)]
    }
}
