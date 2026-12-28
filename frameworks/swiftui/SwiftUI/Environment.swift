// LogicBridge SwiftUI — Environment.swift
// The remaining built-in environment values Logic's key paths refer to, with the small types they use.
import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import AppKit

extension Image {
    public enum Scale: Hashable {
        case small
        case medium
        case large
    }
}

extension Text {
    public enum TruncationMode: Hashable {
        case head
        case tail
        case middle
    }
    public enum Case: Hashable {
        case uppercase
        case lowercase
    }
}

public enum DynamicTypeSize: Hashable, Comparable, CaseIterable {
    case xSmall, small, medium, large, xLarge, xxLarge, xxxLarge
    case accessibility1, accessibility2, accessibility3, accessibility4, accessibility5
}

public enum UserInterfaceSizeClass: Hashable {
    case compact
    case regular
}

@frozen
public enum Visibility: Hashable, CaseIterable {
    case automatic
    case visible
    case hidden
}

public struct PresentationMode {
    public internal(set) var isPresented: Bool
    internal var action: () -> Void = {}
    public mutating func dismiss() { action() }
}

public struct DismissAction {
    internal var action: (() -> Void)?
    public func callAsFunction() {
        if let action = action { action() } else { _unsupported("dismiss() outside a presentation (ignored)") }
    }
}

public struct ButtonBorderShape: Equatable {
    internal var raw: Int
    public static let automatic = ButtonBorderShape(raw: 0)
    public static let capsule = ButtonBorderShape(raw: 1)
    public static let roundedRectangle = ButtonBorderShape(raw: 2)
    public static let circle = ButtonBorderShape(raw: 3)
}

public struct MenuOrder: Equatable, Hashable {
    internal var raw: Int
    public static let automatic = MenuOrder(raw: 0)
    public static let priority = MenuOrder(raw: 1)
    public static let fixed = MenuOrder(raw: 2)
}

/// The tint also supplies the fallback on a transparent, uncomposited layer.
public struct Material: ShapeStyle {
    internal var white: CGFloat
    internal var alpha: CGFloat
    public static let ultraThin = Material(white: 0.96, alpha: 0.55)
    public static let thin = Material(white: 0.96, alpha: 0.7)
    public static let regular = Material(white: 0.96, alpha: 0.82)
    public static let thick = Material(white: 0.96, alpha: 0.9)
    public static let ultraThick = Material(white: 0.96, alpha: 0.96)
    public static let bar = Material(white: 0.93, alpha: 0.9)
    public func _apply(to shape: inout _ShapeStyle_Shape) {
        let tint = shape.environment.colorScheme == .dark ? 1 - white : white
        var paint = NSColorBox(NSColor(white: tint, alpha: alpha))
        paint.materialWhite = tint
        shape.result = paint
    }
}

@usableFromInline
internal class AnyShapeStyleBox {
    func apply(to shape: inout _ShapeStyle_Shape) {}
    func isEqual(to other: AnyShapeStyleBox) -> Bool { self === other }
}
internal final class _ShapeStyleBox<S: ShapeStyle>: AnyShapeStyleBox {
    let style: S
    init(_ style: S) { self.style = style }
    override func apply(to shape: inout _ShapeStyle_Shape) { style._apply(to: &shape) }
}

@frozen
public struct AnyShapeStyle: ShapeStyle {
    @usableFromInline
    @frozen
    internal struct Storage: Equatable {
        internal var box: AnyShapeStyleBox
        @usableFromInline internal static func == (lhs: Storage, rhs: Storage) -> Bool { lhs.box === rhs.box || lhs.box.isEqual(to: rhs.box) }
    }
    @usableFromInline internal var storage: Storage
    public init<S: ShapeStyle>(_ style: S) { storage = Storage(box: _ShapeStyleBox(style)) }
    public func _apply(to shape: inout _ShapeStyle_Shape) { storage.box.apply(to: &shape) }
}

extension EnvironmentValues {
    private func value<T>(_ name: String, _ fallback: T) -> T { _misc[name] as? T ?? fallback }

    public var imageScale: Image.Scale {
        get { value("imageScale", .medium) }
        set { _misc["imageScale"] = newValue }
    }
    public var isPresented: Bool { value("isPresented", false) }
    public var lineSpacing: CGFloat {
        get { value("lineSpacing", 0) }
        set { _misc["lineSpacing"] = newValue }
    }
    public var displayScale: CGFloat {
        get { value("displayScale", 1) }
        set { _misc["displayScale"] = newValue }
    }
    public var pixelLength: CGFloat { 1 / displayScale }
    public var truncationMode: Text.TruncationMode {
        get { value("truncationMode", .tail) }
        set { _misc["truncationMode"] = newValue }
    }
    public var dynamicTypeSize: DynamicTypeSize {
        get { value("dynamicTypeSize", .large) }
        set { _misc["dynamicTypeSize"] = newValue }
    }
    public var allowsTightening: Bool {
        get { value("allowsTightening", false) }
        set { _misc["allowsTightening"] = newValue }
    }
    public var presentationMode: Binding<PresentationMode> {
        let dismiss = self.dismiss
        return .constant(PresentationMode(isPresented: isPresented, action: { dismiss() }))
    }
    @usableFromInline internal var _buttonBorderShape: ButtonBorderShape {
        get { value("buttonBorderShape", .automatic) }
        set { _misc["buttonBorderShape"] = newValue }
    }
    public var backgroundMaterial: Material? {
        get { value("backgroundMaterial", nil) }
        set { _misc["backgroundMaterial"] = newValue }
    }
    public var minimumScaleFactor: CGFloat {
        get { value("minimumScaleFactor", 1) }
        set { _misc["minimumScaleFactor"] = newValue }
    }
    public var horizontalSizeClass: UserInterfaceSizeClass? {
        get { value("horizontalSizeClass", .regular) }
        set { _misc["horizontalSizeClass"] = newValue }
    }
    /// The second of several foreground styles: a symbol's filled shape has it, the sign inside the first.
    internal var _secondForeground: Color? {
        get { value("_secondForeground", nil) }
        set { _misc["_secondForeground"] = newValue }
    }
    public var symbolRenderingMode: SymbolRenderingMode? {
        get { value("symbolRenderingMode", nil) }
        set { _misc["symbolRenderingMode"] = newValue }
    }
    public var menuIndicatorVisibility: Visibility {
        get { value("menuIndicatorVisibility", .automatic) }
        set { _misc["menuIndicatorVisibility"] = newValue }
    }
    public var accessibilityReduceMotion: Bool { false }
    @usableFromInline internal var tint: AnyShapeStyle? {
        get { value("tint", nil) }
        set { _misc["tint"] = newValue }
    }
    @usableFromInline internal var tintColor: Color? {
        get { _accentColor }
        set { _accentColor = newValue }
    }
    public var dismiss: DismissAction { DismissAction(action: _misc["dismiss"] as? () -> Void) }
    public var textCase: Text.Case? {
        get { value("textCase", nil) }
        set { _misc["textCase"] = newValue }
    }
    public var menuOrder: MenuOrder {
        get { value("menuOrder", .automatic) }
        set { _misc["menuOrder"] = newValue }
    }
}
