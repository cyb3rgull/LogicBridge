// SwiftUI (LogicBridge) – third part of the API Logic Pro 13's content browser uses (see Batch13a/b).
import Foundation
import AppKit

extension View {
    @inlinable public func safeAreaInset<V: View>(edge: VerticalEdge, alignment: HorizontalAlignment = .center, spacing: CGFloat? = nil,
                                                  @ViewBuilder content: () -> V) -> some View {
        modifier(_InsetViewModifier(content: content(), edge: edge == .top ? .top : .bottom, regions: .container, spacing: spacing, alignmentKey: alignment.key))
    }
    @_disfavoredOverload
    public func padding(_ insets: EdgeInsets) -> some View { modifier(_PaddingLayout(edges: .all, insets: insets)) }
}

extension GeometryProxy {
    public func frame<C: CoordinateSpaceProtocol>(in coordinateSpace: C) -> CGRect { frame(in: coordinateSpace.coordinateSpace) }
}

extension ProgressView where CurrentValueLabel == EmptyView {
    public init(_ titleKey: LocalizedStringKey) where Label == Text { self.init(label: { Text(titleKey) }) }
}

extension NavigationLink where Destination == Never {
    /// A link that presents the destination that `navigationDestination(for:)` registers for the value's type.
    public init<P: Hashable>(value: P?, @ViewBuilder label: () -> Label) {
        self.destination = nil
        self.value = value.map { AnyHashable($0) }
        self.label = label()
    }
    public init<P: Decodable & Encodable & Hashable>(value: P?, @ViewBuilder label: () -> Label) {
        self.destination = nil
        self.value = value.map { AnyHashable($0) }
        self.label = label()
    }
}
extension NavigationPath {
    public mutating func append<V: Decodable & Encodable & Hashable>(_ value: V) { _items.append(AnyHashable(value)) }
    public init<S: Sequence>(_ elements: S) where S.Element: Decodable & Encodable & Hashable {
        self.init()
        for e in elements { _items.append(AnyHashable(e)) }
    }
}

extension NavigationStack {
    public init(path: Binding<NavigationPath>, @ViewBuilder root: () -> Root) where Data == NavigationPath {
        self.init(root: root)
        readPath = { path.wrappedValue._items }
        addValue = { path.wrappedValue._items.append($0) }
        removeValue = { if !path.wrappedValue.isEmpty { path.wrappedValue.removeLast() } }
    }
}

extension ModifiedContent where Modifier == AccessibilityAttachmentModifier {
    public func accessibilityHint(_ hint: Text) -> ModifiedContent<Content, AccessibilityAttachmentModifier> {
        var copy = self; copy.modifier.info.hint = hint._string(EnvironmentValues()); return copy
    }
    public func accessibilityHint<S: StringProtocol>(_ hint: S) -> ModifiedContent<Content, AccessibilityAttachmentModifier> {
        var copy = self; copy.modifier.info.hint = String(hint); return copy
    }
    public func accessibilityLabel<S: StringProtocol>(_ label: S) -> ModifiedContent<Content, AccessibilityAttachmentModifier> {
        var copy = self; copy.modifier.info.label = String(label); return copy
    }
    public func accessibilityValue(_ value: Text) -> ModifiedContent<Content, AccessibilityAttachmentModifier> {
        var copy = self; copy.modifier.info.value = value._string(EnvironmentValues()); return copy
    }
    public func accessibilityRemoveTraits(_ traits: AccessibilityTraits) -> ModifiedContent<Content, AccessibilityAttachmentModifier> {
        var copy = self; copy.modifier.info.traits.subtract(traits); return copy
    }
    public func accessibility(removeTraits traits: AccessibilityTraits) -> ModifiedContent<Content, AccessibilityAttachmentModifier> {
        accessibilityRemoveTraits(traits)
    }
}

public struct AccessibilityCustomContentKey: Equatable {
    internal var label: Text
    internal var id: String
    public init(_ label: Text, id: String) { self.label = label; self.id = id }
}

extension LocalizedStringKey.StringInterpolation {
    public mutating func appendInterpolation(_ text: Text) { appendInterpolation(text._string(EnvironmentValues())) }
    public mutating func appendInterpolation(_ image: Image) {
        key += "%@"
        arguments.append(LocalizedStringKey.FormatArgument(value: "" as NSString, image: image))
    }
}

extension HorizontalAlignment {
    /// Where a list row's separator starts: the leading edge of the row here.
    public static var listRowSeparatorLeading: HorizontalAlignment { .leading }
}

extension Text {
    public func monospaced(_ isActive: Bool = true) -> Text {
        isActive ? font(Font.system(size: 13, weight: .regular, design: .monospaced)) : self
    }
    public func strikethrough(_ isActive: Bool = true, color: Color? = nil) -> Text {
        if isActive { _unsupported("Text.strikethrough (the line is not drawn)") }
        return self
    }
    public func accessibilityLabel<S: StringProtocol>(_ label: S) -> Text { self }   // read by assistive technologies only
    public init<F: FormatStyle>(_ input: F.FormatInput, format: F) where F.FormatInput: Equatable, F.FormatOutput == String {
        self.init(verbatim: format.format(input))
    }
    public init(_ image: Image) {
        _unsupported("Text(Image) (the image is not drawn inside text)")
        self.init(verbatim: "")
    }
}

extension Color: CustomStringConvertible {
    public var description: String {
        let c = provider.resolve(EnvironmentValues()).color.usingColorSpaceName("NSCalibratedRGBColorSpace") ?? NSColor.black
        return String(format: "#%02X%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255), Int(c.alphaComponent * 255))
    }
    public init(_ cgColor: CGColor) {
        let n = CGColorGetNumberOfComponents(cgColor)
        let comps = Array(UnsafeBufferPointer(start: CGColorGetComponents(cgColor), count: n))
        if n >= 4 { self.init(.sRGB, red: Double(comps[0]), green: Double(comps[1]), blue: Double(comps[2]), opacity: Double(comps[3])) }
        else if n == 2 { self.init(.sRGB, white: Double(comps[0]), opacity: Double(comps[1])) }
        else { self.init(.sRGB, white: 0, opacity: Double(CGColorGetAlpha(cgColor))) }
    }
}
extension NSColor {
    public convenience init(_ color: Color) {
        let c = color.provider.resolve(EnvironmentValues()).color.usingColorSpaceName("NSCalibratedRGBColorSpace") ?? NSColor.black
        self.init(srgbRed: c.redComponent, green: c.greenComponent, blue: c.blueComponent, alpha: c.alphaComponent)
    }
}

extension Image {
    /// A symbol drawn at the given variable value (0…1). The value-dependent layers are not varied here.
    public init(systemName: String, variableValue: Double?) { self.init(systemName: systemName) }
}

extension Button {
    public init(role: ButtonRole?, action: @escaping () -> Void, @ViewBuilder label: () -> Label) {
        self.init(action: action, label: label)
        self.role = role
    }
}

// The single-argument onChange form stores the prior callback. It observes
// subsequent transitions only. The newer overloads use _ChangeModifier.
@frozen
public struct _ValueActionModifier<Value: Equatable>: ViewModifier {
    public var value: Value
    public var action: (Value) -> Void
    public init(value: Value, action: @escaping (Value) -> Void) {
        self.value = value
        self.action = action
    }
    public typealias Body = Never
}
internal final class _PriorChange<Value: Equatable> {
    var last: _ValueActionModifier<Value>
    init(_ initial: _ValueActionModifier<Value>) { last = initial }
}
extension _ValueActionModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let slot: _PriorChange<Value> = ctx.host.slot(ctx.path.appending(-4001)) { _PriorChange(self) }
        let previous = slot.last
        slot.last = self
        if previous.value != value {
            let new = value
            DispatchQueue.main.async { previous.action(new) }
        }
        return content(ctx)
    }
}
extension ForEach {
    // Older clients use the extension spelling of the same Swift ABI.
    @_silgen_name("$s7SwiftUI7ForEachVAAE6create_2id7contentACyxq_q0_Gx_s7KeyPathCy7ElementQzq_Gq0_AKctFZ")
    public static func _createInExtension(_ data: Data, id: KeyPath<Data.Element, ID>,
                              content: @escaping (Data.Element) -> Content) -> Self {
        Self.create(data, id: id, content: content)
    }
}
internal struct _InheritedKerning: EnvironmentKey {
    static var defaultValue: CGFloat? { nil }
}
extension View {
    public func kerning(_ amount: CGFloat) -> some View {
        transformEnvironment(\EnvironmentValues._inheritedKern) { $0 = amount }
    }
}
extension EnvironmentValues {
    internal var _inheritedKern: CGFloat? {
        get { self[_InheritedKerning.self] }
        set { self[_InheritedKerning.self] = newValue }
    }
}
