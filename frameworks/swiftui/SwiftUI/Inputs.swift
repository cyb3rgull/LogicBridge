// LogicBridge SwiftUI — Inputs.swift
// Picker, Menu, TextField, ProgressView.
import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import AppKit

// MARK: - Native menus

/// Target of the items of a menu built from SwiftUI content: runs the closure stored for the chosen item.
internal final class _MenuActions: NSObject {
    var actions: [() -> Void] = []
    @objc func choose(_ sender: NSMenuItem) {
        let index = sender.tag
        if sender.isEnabled && index >= 0 && index < actions.count { actions[index]() }
    }
    func item(_ title: String, checked: Bool = false, _ action: @escaping () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(_MenuActions.choose(_:)), keyEquivalent: "")
        item.target = self
        item.tag = actions.count
        item.state = checked ? 1 : 0
        actions.append(action)
        return item
    }
}

/// Fills an AppKit menu from resolved elements: buttons become items, dividers separators, menus submenus.
internal func _fill(menu: NSMenu, from elements: [_Element], actions: _MenuActions) {
    var afterItem = false, atSection = false // R563: sections of a menu are set apart by separators, none at the ends
    for element in elements {
        var handled = false
        if element is _MenuSectionEdge { atSection = afterItem; continue }
        if atSection { menu.addItem(NSMenuItem.separator()); atSection = false }
        afterItem = true
        element.walk { e in
            if handled { return }
            if let picker = e as? _MenuPickerElement {
                var into = menu
                if picker.inline {
                    if let title = picker.title, !title.isEmpty {
                        let head = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                        head.isEnabled = false
                        menu.addItem(head)
                    }
                } else {
                    let item = NSMenuItem(title: picker.title ?? "", action: nil, keyEquivalent: "")
                    into = NSMenu(title: item.title)
                    into.autoenablesItems = false
                    item.submenu = into
                    menu.addItem(item)
                }
                for (index, title) in picker.titles.enumerated() {
                    let choose = picker.choose
                    into.addItem(actions.item(title, checked: index == picker.selectedIndex) { choose(index) })
                }
                handled = true
                return
            }
            if let sub = e as? _MenuElement {
                let item = NSMenuItem(title: _plainText(of: sub.label) ?? "", action: nil, keyEquivalent: "")
                let submenu = NSMenu(title: item.title)
                submenu.autoenablesItems = false
                _fill(menu: submenu, from: sub.items(), actions: actions)
                item.submenu = submenu
                menu.addItem(item)
                handled = true
            } else if let button = e as? _ButtonElement {
                let item = actions.item(_plainText(of: button) ?? "", checked: button.checked, button.action)
                item.isEnabled = button.enabled
                menu.addItem(item)
                handled = true
            } else if e is _DividerMarker {
                menu.addItem(NSMenuItem.separator())
                afterItem = false
                handled = true
            }
        }
        if !handled, let title = _plainText(of: element) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
    }
}

internal protocol _DividerMarker {}

/// R563: what is resolved for the items of a menu, where a picker is a group of items (or a submenu) and not a control.
internal struct _InMenuKey: EnvironmentKey {
    static var defaultValue: Bool { false }
}
internal final class _MenuSectionEdge: _Element {
    override func sizeThatFits(_ p: _Proposal) -> CGSize { _rect(0, 0, 0, 0).size }
}
internal final class _MenuPickerElement: _Element {
    let title: String?
    let titles: [String]
    let selectedIndex: Int?
    let inline: Bool
    let choose: (Int) -> Void
    init(title: String?, titles: [String], selectedIndex: Int?, inline: Bool, choose: @escaping (Int) -> Void) {
        self.title = title; self.titles = titles; self.selectedIndex = selectedIndex; self.inline = inline; self.choose = choose
        super.init()
    }
    override func sizeThatFits(_ p: _Proposal) -> CGSize { _rect(0, 0, 0, 0).size }
}

internal func _popUp(_ menu: NSMenu, at point: CGPoint, in host: _Host) {
    guard let view = host.view else { return }
    _ = menu.popUp(positioning: nil, at: point, in: view)
    host.invalidate()
}

// MARK: - Menu

public struct MenuStyleConfiguration {
    internal let labelSource: _LabelSource
    internal let contentSource: _LabelSource
    internal var primaryAction: (() -> Void)? = nil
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
}
extension MenuStyleConfiguration.Label: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { source.resolve(ctx) }
}
extension MenuStyleConfiguration.Content: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { source.resolve(ctx) }
}

public protocol MenuStyle {
    associatedtype Body: View
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
    typealias Configuration = MenuStyleConfiguration
}
public struct DefaultMenuStyle: MenuStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { Menu(configuration) }
}
extension MenuStyle where Self == DefaultMenuStyle {
    public static var automatic: Self { Self() }
}
public struct BorderedButtonMenuStyle: MenuStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { Menu(configuration) }
}
public struct BorderlessButtonMenuStyle: MenuStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { Menu(configuration) }
}
internal struct _MenuBorderKey: EnvironmentKey {
    static var defaultValue: Bool { true }
}

/// R565: a menu style of the app's own draws the menu (Beat Breaker's "..." button got a system frame instead).
internal struct _AnyMenuStyle {
    let make: (MenuStyleConfiguration, _Context) -> [_Element]
}
internal struct _MenuStyleKey: EnvironmentKey {
    static var defaultValue: _AnyMenuStyle? { nil }
}

internal final class _MenuElement: _InteractiveElement {
    let label: _Element
    let items: () -> [_Element]
    let bordered: Bool
    var origin = _zeroPoint
    let showsIndicator: Bool
    init(label: _Element, path: _Path, bordered: Bool, showsIndicator: Bool, items: @escaping () -> [_Element]) {
        self.label = label; self.items = items; self.bordered = bordered; self.showsIndicator = showsIndicator
        super.init()
        self.path = path
    }
    override var children: [_Element] { [label] }
    override func paintsLike(_ other: _Element) -> Bool {
        (other as? _MenuElement).map { $0.bordered == bordered && $0.showsIndicator == showsIndicator } ?? false
    }
    private var inset: CGFloat { bordered ? 8 : 0 }
    override func sizeThatFits(_ p: _Proposal) -> CGSize {
        let s = label.sizeThatFits(.unspecified)
        return CGSize(width: s.width + inset * 2 + (showsIndicator ? 14 : 0), height: max(bordered ? 22 : 0, s.height + (bordered ? 4 : 0)))
    }
    override func place(in rect: CGRect) {
        frame = rect
        let s = label.sizeThatFits(.unspecified)
        label.place(in: _rect(inset, (rect.size.height - s.height) / 2, s.width, s.height))
    }
    override func positionPlatformViews(_ origin: CGPoint, _ host: _Host) {
        self.origin = origin
        super.positionPlatformViews(origin, host)
    }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        let bounds = _rect(0, 0, frame.size.width, frame.size.height)
        if bordered {
            NSColor.controlColor.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        }
        guard showsIndicator else { super.draw(dc); return }
        // The down-pointing chevron that marks a menu.
        let x = bounds.size.width - inset - 8, y = bounds.size.height / 2 - 1.5
        let chevron = NSBezierPath()
        chevron.move(to: CGPoint(x: x, y: y)); chevron.line(to: CGPoint(x: x + 3.5, y: y + 3.5)); chevron.line(to: CGPoint(x: x + 7, y: y))
        chevron.lineWidth = 1.5
        NSColor.secondaryLabelColor.setStroke()
        chevron.stroke()
        super.draw(dc)
    }
    override func hit(_ point: CGPoint) -> _InteractiveElement? {
        _rect(0, 0, frame.size.width, frame.size.height)._contains(point) ? self : nil
    }
    override func mouseDown(_ host: _Host) {
        let menu = NSMenu(title: "")
        menu.autoenablesItems = false
        let actions = _MenuActions()
        _fill(menu: menu, from: items(), actions: actions)
        _popUp(menu, at: CGPoint(x: origin.x, y: origin.y + frame.size.height + 2), in: host)
        withExtendedLifetime(actions) {}
    }
}

public struct Menu<Label: View, Content: View>: View {
    internal var label: _LabelSource
    internal var content: _LabelSource
    /// R526: Menu(content:label:primaryAction:) - the label performs this action, the chevron opens the menu.
    internal var primaryAction: (() -> Void)? = nil
    public init(@ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) {
        let l = label(), c = content()
        self.label = _LabelSource { _resolveView(l, $0) }
        self.content = _LabelSource { _resolveView(c, $0) }
    }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension Menu {
    public init<S>(_ title: S, @ViewBuilder content: () -> Content) where Label == Text, S: StringProtocol {
        self.init(content: content, label: { Text(title) })
    }
    public init(_ titleKey: LocalizedStringKey, @ViewBuilder content: () -> Content) where Label == Text {
        self.init(content: content, label: { Text(titleKey) })
    }
}
extension Menu where Label == MenuStyleConfiguration.Label, Content == MenuStyleConfiguration.Content {
    public init(_ configuration: MenuStyleConfiguration) {
        label = configuration.labelSource
        content = configuration.contentSource
        primaryAction = configuration.primaryAction
    }
}
extension Menu: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        let content = self.content
        if let style = ctx.env[_MenuStyleKey.self] { // (its body is a Menu again, in the system's look)
            var inner = ctx.child(-60)
            inner.env[_MenuStyleKey.self] = nil
            return style.make(MenuStyleConfiguration(labelSource: label, contentSource: content, primaryAction: primaryAction), inner)
        }
        var itemsCtx = ctx.child(1)
        itemsCtx.env[_InMenuKey.self] = true
        if let primary = primaryAction {
            let enabled = ctx.env._isEnabled
            let bordered = ctx.env[_MenuBorderKey.self]
            let labelElement = _PaddingElement(_single(label.resolve(ctx.child(0))), EdgeInsets(top: 2, leading: bordered ? 8 : 0, bottom: 2, trailing: 4))
            let button = _ButtonElement(labelElement, path: ctx.path.appending(-7), enabled: enabled, action: primary)
            let chevron = _MenuElement(label: _ZStackElement(children: [], alignment: .center), path: ctx.path, bordered: false, showsIndicator: true) {
                content.resolve(itemsCtx)
            }
            return [_StackElement(children: [button, chevron], axis: .horizontal, spacing: 0, crossAlignment: 0.5)]
        }
        if let style = ctx.env._buttonStyle, !style.primitive, !(style.style is PlainButtonStyle) {
            // R562: a button style of the app's own draws the menu too, with its own arrow if it wants one. (Ours came on top of it: two arrows.)
            let look = _single(style.make(label, nil, false, {}, ctx.child(0)))
            return [_MenuElement(label: look, path: ctx.path, bordered: false, showsIndicator: ctx.env.menuIndicatorVisibility == .visible) {
                content.resolve(itemsCtx)
            }]
        }
        // (a button style without a frame takes the menu's too)
        let bare = ctx.env._buttonStyle.map { $0.style is PlainButtonStyle || $0.style is BorderlessButtonStyle } ?? false
        return [_MenuElement(label: _single(label.resolve(ctx.child(0))), path: ctx.path, bordered: ctx.env[_MenuBorderKey.self] && !bare, showsIndicator: ctx.env.menuIndicatorVisibility != .hidden) {
            content.resolve(itemsCtx)
        }]
    }
}
extension View {
    public func menuStyle<S: MenuStyle>(_ style: S) -> some View {
        modifier(_EnvironmentChange {
            let system = S.self == DefaultMenuStyle.self || S.self == BorderedButtonMenuStyle.self || S.self == BorderlessButtonMenuStyle.self
            if system { $0[_MenuBorderKey.self] = !(S.self == BorderlessButtonMenuStyle.self) }
            $0[_MenuStyleKey.self] = system ? nil : _AnyMenuStyle { configuration, ctx in _resolveView(style.makeBody(configuration: configuration), ctx) }
        })
    }
    public func contextMenu<MenuItems: View>(@ViewBuilder menuItems: () -> MenuItems) -> some View {
        modifier(_ContextMenuModifier(items: menuItems()))
    }
}

internal final class _ContextMenuElement: _WrapperElement {
    let items: () -> [_Element]
    init(_ child: _Element, items: @escaping () -> [_Element]) { self.items = items; super.init(child) }
}
internal struct _ContextMenuModifier<Items: View>: ViewModifier, _PrimitiveModifier {
    let items: Items
    typealias Body = Never
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let items = self.items
        var itemsCtx = ctx.child(-3000)
        itemsCtx.env[_InMenuKey.self] = true
        return _each(content(ctx), ctx.path) { child, _ in _ContextMenuElement(child) { _resolveView(items, itemsCtx) } }
    }
}

// MARK: - Picker

public protocol PickerStyle {}
public struct DefaultPickerStyle: PickerStyle { public init() {} }
public struct MenuPickerStyle: PickerStyle { public init() {} }
public struct PopUpButtonPickerStyle: PickerStyle { public init() {} }
public struct RadioGroupPickerStyle: PickerStyle { public init() {} }
public struct SegmentedPickerStyle: PickerStyle { public init() {} }
public struct InlinePickerStyle: PickerStyle { public init() {} }

internal enum _PickerKind { case popUp, radio, segmented }
internal struct _PickerKindKey: EnvironmentKey {
    static var defaultValue: _PickerKind { .popUp }
}
internal struct _LabelsHiddenKey: EnvironmentKey {
    static var defaultValue: Bool { false }
}
internal struct _RadioHorizontalKey: EnvironmentKey {
    static var defaultValue: Bool { false }
}

extension View {
    public func pickerStyle<S: PickerStyle>(_ style: S) -> some View {
        modifier(_EnvironmentChange {
            if S.self == RadioGroupPickerStyle.self || S.self == InlinePickerStyle.self { $0[_PickerKindKey.self] = .radio }
            else if S.self == SegmentedPickerStyle.self { $0[_PickerKindKey.self] = .segmented }
            else { $0[_PickerKindKey.self] = .popUp }
        })
    }
    public func labelsHidden() -> some View { modifier(_EnvironmentChange { $0[_LabelsHiddenKey.self] = true }) }
    public func horizontalRadioGroupLayout() -> some View { modifier(_EnvironmentChange { $0[_RadioHorizontalKey.self] = true }) }
}

/// The pop-up button of a picker: shows the selected option, opens a menu of all options.
internal final class _PopUpElement: _InteractiveElement {
    let current: _Element?
    let titles: [String]
    let selectedIndex: Int?
    let choose: (Int) -> Void
    var origin = _zeroPoint
    let widest: CGFloat
    init(current: _Element?, widest: CGFloat, titles: [String], selectedIndex: Int?, path: _Path, choose: @escaping (Int) -> Void) {
        self.current = current; self.titles = titles; self.selectedIndex = selectedIndex; self.choose = choose; self.widest = widest
        super.init()
        self.path = path
    }
    override var children: [_Element] { current.map { [$0] } ?? [] }
    override func sizeThatFits(_ p: _Proposal) -> CGSize { CGSize(width: widest + 8 + 24, height: 22) }
    override func place(in rect: CGRect) {
        frame = rect
        if let current = current {
            let s = current.sizeThatFits(.unspecified)
            current.place(in: _rect(8, (rect.size.height - s.height) / 2, min(s.width, max(0, rect.size.width - 32)), s.height))
        }
    }
    override func positionPlatformViews(_ origin: CGPoint, _ host: _Host) {
        self.origin = origin
        super.positionPlatformViews(origin, host)
    }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        let bounds = _rect(0, 0, frame.size.width, frame.size.height)
        NSColor.controlColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        // R563: the arrow of a Windows list, instead of the coloured cap of macOS.
        let x = bounds.size.width - 18, y = bounds.size.height / 2 - 2
        let chevron = NSBezierPath()
        chevron.move(to: CGPoint(x: x, y: y)); chevron.line(to: CGPoint(x: x + 4, y: y + 4)); chevron.line(to: CGPoint(x: x + 8, y: y))
        chevron.lineWidth = 1.2
        NSColor.secondaryLabelColor.setStroke()
        chevron.stroke()
        super.draw(dc)
    }
    override func hit(_ point: CGPoint) -> _InteractiveElement? {
        _rect(0, 0, frame.size.width, frame.size.height)._contains(point) ? self : nil
    }
    override func mouseDown(_ host: _Host) {
        let menu = NSMenu(title: "")
        menu.autoenablesItems = false
        let actions = _MenuActions()
        for (index, title) in titles.enumerated() {
            let choose = self.choose
            menu.addItem(actions.item(title, checked: index == selectedIndex) { choose(index) })
        }
        _popUp(menu, at: CGPoint(x: origin.x, y: origin.y + frame.size.height + 2), in: host)
        withExtendedLifetime(actions) {}
    }
}

internal final class _RadioElement: _InteractiveElement {
    let label: _Element
    let selected: Bool
    let choose: () -> Void
    init(label: _Element, selected: Bool, path: _Path, choose: @escaping () -> Void) {
        self.label = label; self.selected = selected; self.choose = choose
        super.init()
        self.path = path
    }
    override var children: [_Element] { [label] }
    override func sizeThatFits(_ p: _Proposal) -> CGSize {
        let s = label.sizeThatFits(.unspecified)
        return CGSize(width: s.width + 20, height: max(16, s.height))
    }
    override func place(in rect: CGRect) {
        frame = rect
        let s = label.sizeThatFits(.unspecified)
        label.place(in: _rect(20, (rect.size.height - s.height) / 2, s.width, s.height))
    }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        let circle = _rect(1, (frame.size.height - 14) / 2, 14, 14)
        (selected ? NSColor.controlAccentColor : NSColor.controlColor).setFill()
        NSBezierPath(ovalIn: circle).fill()
        if selected {
            NSColor.white.setFill()
            NSBezierPath(ovalIn: _rect(circle.origin.x + 4.5, circle.origin.y + 4.5, 5, 5)).fill()
        }
        super.draw(dc)
    }
    override func hit(_ point: CGPoint) -> _InteractiveElement? {
        _rect(0, 0, frame.size.width, frame.size.height)._contains(point) ? self : nil
    }
    override func mouseDown(_ host: _Host) { choose() }
}

public struct Picker<Label: View, SelectionValue: Hashable, Content: View>: View {
    internal var selection: Binding<SelectionValue>
    internal var label: Label
    internal var content: Content
    public init(selection: Binding<SelectionValue>, label: Label, @ViewBuilder content: () -> Content) {
        self.selection = selection
        self.label = label
        self.content = content()
    }
    public init(selection: Binding<SelectionValue>, @ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) {
        self.selection = selection
        self.label = label()
        self.content = content()
    }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension Picker where Label == Text {
    public init(_ titleKey: LocalizedStringKey, selection: Binding<SelectionValue>, @ViewBuilder content: () -> Content) {
        self.selection = selection
        label = Text(titleKey)
        self.content = content()
    }
    public init<S: StringProtocol>(_ title: S, selection: Binding<SelectionValue>, @ViewBuilder content: () -> Content) {
        self.selection = selection
        label = Text(title)
        self.content = content()
    }
}
extension Picker: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        let options = _resolveView(content, ctx.child(0))
        let selection = self.selection
        let host = ctx.host
        let selectedIndex = options.firstIndex { _tag(of: $0, matches: selection.wrappedValue) }
        let choose: (Int) -> Void = { index in
            guard index < options.count, let value = _tagValue(of: options[index], as: SelectionValue.self) else { return }
            selection.wrappedValue = value
            host.invalidate()
        }
        if ctx.env[_InMenuKey.self] {
            let title = ctx.env[_LabelsHiddenKey.self] ? nil : _resolveView(label, ctx.child(1)).compactMap { _plainText(of: $0) }.first
            return [_MenuPickerElement(title: title, titles: options.map { _plainText(of: $0) ?? "" }, selectedIndex: selectedIndex,
                                       inline: ctx.env[_PickerKindKey.self] != .popUp, choose: choose)]
        }
        var control: _Element
        switch ctx.env[_PickerKindKey.self] {
        case .radio, .segmented:
            if ctx.env[_PickerKindKey.self] == .segmented { _unsupported("segmented picker style (shown as radio buttons)") }
            var radios: [_Element] = []
            for (index, option) in options.enumerated() {
                radios.append(_RadioElement(label: option, selected: index == selectedIndex, path: ctx.path.appending(-10 - index)) { choose(index) })
            }
            control = _StackElement(children: radios, axis: ctx.env[_RadioHorizontalKey.self] ? .horizontal : .vertical, spacing: 6, crossAlignment: 0)
        case .popUp:
            var widest: CGFloat = 0
            for option in options { widest = max(widest, option.sizeThatFits(.unspecified).width) }
            control = _PopUpElement(current: selectedIndex.map { options[$0] }, widest: widest, titles: options.map { _plainText(of: $0) ?? "" },
                                    selectedIndex: selectedIndex, path: ctx.path, choose: choose)
        }
        if ctx.env[_LabelsHiddenKey.self] { return [control] }
        let labels = _resolveView(label, ctx.child(1))
        if labels.isEmpty { return [control] }
        return [_StackElement(children: [_single(labels), control], axis: .horizontal, spacing: 8, crossAlignment: 0.5)]
    }
}

// MARK: - ProgressView

public struct ProgressViewStyleConfiguration {
    public struct Label: View {
        internal let source: _LabelSource
        public typealias Body = Never
        public var body: Never { _primitiveBody(Self.self) }
    }
    public struct CurrentValueLabel: View {
        internal let source: _LabelSource
        public typealias Body = Never
        public var body: Never { _primitiveBody(Self.self) }
    }
    public let fractionCompleted: Double?
    public var label: Label?
    public var currentValueLabel: CurrentValueLabel?
}
extension ProgressViewStyleConfiguration.Label: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { source.resolve(ctx) }
}
extension ProgressViewStyleConfiguration.CurrentValueLabel: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { source.resolve(ctx) }
}
public protocol ProgressViewStyle {
    associatedtype Body: View
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
    typealias Configuration = ProgressViewStyleConfiguration
}
public struct LinearProgressViewStyle: ProgressViewStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { _ProgressBar(fraction: configuration.fractionCompleted, linear: true) }
}
public struct CircularProgressViewStyle: ProgressViewStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { _ProgressBar(fraction: configuration.fractionCompleted, linear: false) }
}
public struct DefaultProgressViewStyle: ProgressViewStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        _ProgressBar(fraction: configuration.fractionCompleted, linear: configuration.fractionCompleted != nil)
    }
}

internal final class _ProgressElement: _Element {
    let fraction: Double?
    let linear: Bool
    let tint: NSColor
    init(fraction: Double?, linear: Bool, tint: NSColor) { self.fraction = fraction; self.linear = linear; self.tint = tint }
    override func sizeThatFits(_ p: _Proposal) -> CGSize {
        linear ? CGSize(width: p.width ?? 100, height: 6) : CGSize(width: 16, height: 16)
    }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        let bounds = _rect(0, 0, frame.size.width, frame.size.height)
        if linear {
            NSColor.quaternaryLabelColor.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
            guard let fraction = fraction else {
                _unsupported("indeterminate linear progress animation (the track is drawn empty)")
                return
            }
            tint.setFill()
            let w = bounds.size.width * CGFloat(min(max(fraction, 0), 1))
            if w > 0 { NSBezierPath(roundedRect: _rect(0, 0, max(w, 6), bounds.size.height), xRadius: 3, yRadius: 3).fill() }
        } else {
            // The spinner's twelve spokes, without the rotation animation.
            if fraction == nil { _unsupported("spinning progress animation (the spinner is drawn still)") }
            let c = CGPoint(x: bounds.size.width / 2, y: bounds.size.height / 2), r = min(bounds.size.width, bounds.size.height) / 2
            for i in 0..<12 {
                let angle = CGFloat(i) * .pi / 6
                let spoke = NSBezierPath()
                spoke.move(to: CGPoint(x: c.x + cos(angle) * r * 0.5, y: c.y + sin(angle) * r * 0.5))
                spoke.line(to: CGPoint(x: c.x + cos(angle) * r * 0.95, y: c.y + sin(angle) * r * 0.95))
                spoke.lineWidth = 1.6
                NSColor.secondaryLabelColor.withAlphaComponent(0.25 + 0.75 * CGFloat(i) / 11).setStroke()
                spoke.stroke()
            }
        }
    }
}
internal struct _ProgressBar: View, _PrimitiveView {
    let fraction: Double?
    let linear: Bool
    typealias Body = Never
    var body: Never { _primitiveBody(Self.self) }
    func _resolve(_ ctx: _Context) -> [_Element] {
        let tint = (ctx.env._accentColor?.provider.resolve(ctx.env).color) ?? NSColor.controlAccentColor
        if fraction == nil {
            let activity: _ActivityView = ctx.host.slot(ctx.path.appending(-5900)) { _ActivityView(frame: _rect(0, 0, 16, 16)) }
            activity.linear = linear
            activity.tint = tint
            return [_PlatformElement(view: activity) { [linear] p in linear ? CGSize(width: p.width ?? 100, height: 6) : CGSize(width: 16, height: 16) }]
        }
        return [_ProgressElement(fraction: fraction, linear: linear, tint: tint)]
    }
}
internal struct _ProgressLinearKey: EnvironmentKey {
    static var defaultValue: Bool? { nil }
}

public struct ProgressView<Label: View, CurrentValueLabel: View>: View {
    internal var fraction: Double?
    internal var label: Label?
    internal var currentValueLabel: CurrentValueLabel?
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension ProgressView where CurrentValueLabel == EmptyView {
    public init() where Label == EmptyView {
        fraction = nil
        label = nil
        currentValueLabel = nil
    }
    public init(@ViewBuilder label: () -> Label) {
        fraction = nil
        self.label = label()
        currentValueLabel = nil
    }
}
extension ProgressView {
    public init<V: BinaryFloatingPoint>(value: V?, total: V = 1.0) where Label == EmptyView, CurrentValueLabel == EmptyView {
        fraction = value.map { total > 0 ? Double($0 / total) : 0 }
        label = nil
        currentValueLabel = nil
    }
}
extension ProgressView: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        let linear = ctx.env[_ProgressLinearKey.self] ?? (fraction != nil)
        var parts = _resolveView(_ProgressBar(fraction: fraction, linear: linear), ctx.child(0))
        if let label = label { parts = _resolveView(label, ctx.child(1)) + parts }
        if let current = currentValueLabel { parts += _resolveView(current, ctx.child(2)) }
        return parts.count == 1 ? parts : [_StackElement(children: parts, axis: .vertical, spacing: 4, crossAlignment: 0)]
    }
}
extension View {
    public func progressViewStyle<S: ProgressViewStyle>(_ style: S) -> some View {
        modifier(_EnvironmentChange {
            if S.self == LinearProgressViewStyle.self { $0[_ProgressLinearKey.self] = true }
            else if S.self == CircularProgressViewStyle.self { $0[_ProgressLinearKey.self] = false }
        })
    }
}

// MARK: - TextField

public struct _TextFieldStyleLabel: View {
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension _TextFieldStyleLabel: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { [] }
}
public protocol TextFieldStyle {
    associatedtype _Body: View
    @ViewBuilder func _body(configuration: TextField<Self._Label>) -> Self._Body
    typealias _Label = _TextFieldStyleLabel
}
public struct PlainTextFieldStyle: TextFieldStyle {
    public init() {}
    public func _body(configuration: TextField<Self._Label>) -> some View { configuration }
}
public struct DefaultTextFieldStyle: TextFieldStyle {
    public init() {}
    public func _body(configuration: TextField<Self._Label>) -> some View { configuration }
}
public struct RoundedBorderTextFieldStyle: TextFieldStyle {
    public init() {}
    public func _body(configuration: TextField<Self._Label>) -> some View { configuration }
}
internal struct _TextFieldPlainKey: EnvironmentKey {
    static var defaultValue: Bool { false }
}
extension View {
    public func textFieldStyle<S: TextFieldStyle>(_ style: S) -> some View {
        modifier(_EnvironmentChange { $0[_TextFieldPlainKey.self] = S.self == PlainTextFieldStyle.self })
    }
    public func disableAutocorrection(_ disable: Bool?) -> some View { modifier(EmptyModifier()) }
}

internal protocol _KeyReceiver: AnyObject { func _receive(key: Character, modifiers: EventModifiers) -> Bool }

/// Connects an AppKit text field to the binding of a SwiftUI TextField.
internal final class _TextFieldBridge: NSObject, NSTextFieldDelegate {
    let field: NSTextField
    var text: Binding<String>?
    var onEditingChanged: ((Bool) -> Void)?
    var onCommit: (() -> Void)?
    var editing = false
    init(field: NSTextField = NSTextField(frame: _rect(0, 0, 100, 22))) {
        self.field = field
        super.init()
        field.delegate = self
        field.target = self
        field.action = #selector(_TextFieldBridge.commit(_:))
    }
    deinit { field.removeFromSuperview() }
    @objc func commit(_ sender: Any?) { onCommit?() }
    /// R562: what a key means while the field is edited goes to the views around the field first (`onKeyPress`): arrow keys, Return and Escape in Logic's
    /// search for plug-ins and tracks move in the list below the field.
    weak var hostView: NSView?
    @objc(control:textView:doCommandBySelector:) func command(_ control: AnyObject, textView: AnyObject, selector: Selector) -> Bool {
        let keys: [String: (Character, EventModifiers)] = ["moveDown:": ("\u{F701}", []), "moveUp:": ("\u{F700}", []), "moveDownAndModifySelection:": ("\u{F701}", .shift),
            "moveUpAndModifySelection:": ("\u{F700}", .shift), "insertNewline:": ("\r", []), "cancelOperation:": ("\u{1B}", []), "insertTab:": ("\t", []), "insertBacktab:": ("\t", .shift)]
        guard let key = keys[NSStringFromSelector(selector)], let receiver = hostView as? _KeyReceiver else { return false }
        return receiver._receive(key: key.0, modifiers: key.1)
    }
    @objc func controlTextDidBeginEditing(_ obj: Notification) { editing = true; onEditingChanged?(true) }
    @objc func controlTextDidChange(_ obj: Notification) { text?.wrappedValue = field.stringValue }
    @objc func controlTextDidEndEditing(_ obj: Notification) {
        editing = false
        text?.wrappedValue = field.stringValue
        onEditingChanged?(false)
    }
}

public struct TextField<Label: View>: View {
    internal var label: Label
    internal var text: Binding<String>
    internal var prompt: String?
    internal var onEditingChanged: (Bool) -> Void
    internal var onCommit: () -> Void
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension TextField where Label == Text {
    public init(_ titleKey: LocalizedStringKey, text: Binding<String>, onEditingChanged: @escaping (Bool) -> Void, onCommit: @escaping () -> Void) {
        label = Text(titleKey)
        self.text = text
        prompt = titleKey._resolve(table: nil, bundle: nil)
        self.onEditingChanged = onEditingChanged
        self.onCommit = onCommit
    }
    public init<S: StringProtocol>(_ title: S, text: Binding<String>, onEditingChanged: @escaping (Bool) -> Void, onCommit: @escaping () -> Void) {
        label = Text(title)
        self.text = text
        prompt = String(title)
        self.onEditingChanged = onEditingChanged
        self.onCommit = onCommit
    }
}
extension TextField: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        let bridge: _TextFieldBridge = ctx.host.slot(ctx.path) { _TextFieldBridge() }
        bridge.text = text
        bridge.onEditingChanged = onEditingChanged
        let own = onCommit, submit = ctx.env[_SubmitKey.self], typed = text
        bridge.onCommit = { [weak bridge] in
            if let bridge = bridge, typed.wrappedValue != bridge.field.stringValue { typed.wrappedValue = bridge.field.stringValue }
            own()
            for (triggers, action) in submit where triggers.contains(.text) { action() }
        }
        bridge.hostView = ctx.host.view
        let field = bridge.field
        let plain = ctx.env[_TextFieldPlainKey.self]
        field.isBordered = !plain
        field.isBezeled = !plain
        field.drawsBackground = !plain
        field.setValue(NSNumber(value: plain ? 1 : 0), forKey: "focusRingType")
        field.placeholderString = prompt
        field.font = ctx.host.textFont(ctx.env._font ?? Font.body, ctx.env)
        if !bridge.editing, field.stringValue != text.wrappedValue { field.stringValue = text.wrappedValue }
        // (as high as a line of its font: 17 points for the 13 points of a body text, 23 for the 19 points of Logic's search fields)
        let line = field.font.map { Double(($0.ascender - $0.descender).rounded(.up)) + ($0.pointSize < 14 ? 1 : 0) } ?? 17
        return [_PlatformElement(view: field) { p in CGSize(width: p.width ?? 120, height: max(plain ? 17 : 22, plain ? line : line + 5)) }]
    }
}
