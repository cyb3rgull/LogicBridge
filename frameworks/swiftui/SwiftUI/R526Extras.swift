// LogicBridge SwiftUI — R526Extras.swift
// R526: the InsettableShape overload of background(_:in:fillStyle:) and accessibilityCustomContent.
import Swift
import Foundation
import CoreGraphics
import AppKit

extension View {
    /// The SDK 15 overload for insettable shapes (an opaque result over the same shape background as the Shape one).
    @_disfavoredOverload
    public func background<S: ShapeStyle, T: InsettableShape>(_ style: S, in shape: T, fillStyle: FillStyle = FillStyle()) -> some View {
        modifier(_BackgroundShapeModifier(style: style, shape: shape, fillStyle: fillStyle))
    }

    /// Apple declares `importance` as the Accessibility framework's C enum AXCustomContentImportance, which the SDK of
    /// this build does not contain. Its Swift type is a one-word struct (rawValue: UInt) and is passed exactly like a
    /// UInt, so the function is declared with UInt and exported under Apple's mangled name.
    @_silgen_name("$s7SwiftUI4ViewPAAE26accessibilityCustomContent__10importanceAA08ModifiedF0VyxAA31AccessibilityAttachmentModifierVGAA0ieF3KeyV_AA4TextVSgSo08AXCustomF10ImportanceVtF")
    public func _lbAccessibilityCustomContent(_ key: AccessibilityCustomContentKey, _ value: Text?, importance: UInt)
        -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        let env = EnvironmentValues()
        let entry = (id: key.id, label: key.label._string(env), value: value?._string(env), importance: importance)
        return modifier(AccessibilityAttachmentModifier { $0.customContent.append(entry) })
    }
}

// MARK: - Appearance during resolve (R532)

/// `-[NSAppearance performAsCurrentDrawingAppearance:]` (installed AppKit; not declared by the SDK shim). Sent to an
/// appearance *instance* only: v4 sent +setCurrentAppearance: through `unsafeBitCast(NSAppearance.self as AnyClass, …)`,
/// whose bits are Swift's class-wrapper metadata, not the Objective-C class object (crash in objc_msgSend).
@objc internal protocol _LBAppearanceMessages {
    @objc(performAsCurrentDrawingAppearance:) func lbPerform(_ block: @escaping @convention(block) () -> Void)
}
/// Runs `body` with `appearance` as AppKit's current drawing appearance (AppKit puts the previous one back, also when
/// the block raises). AppKit resolves its dynamic and catalog colours against that appearance. Does nothing special
/// (just runs `body`) when there is no appearance or the installed AppKit lacks the method.
internal enum _AppearanceScope {
    private static let selector = NSSelectorFromString("performAsCurrentDrawingAppearance:")
    static func run(_ appearance: NSAppearance?, _ body: @escaping () -> Void) {
        guard let appearance = appearance, !_lbIsNull(appearance), appearance.responds(to: selector) else { body(); return }
        // `appearance` is a strong local reference for the whole call.
        withExtendedLifetime(appearance) {
            unsafeBitCast(appearance, to: _LBAppearanceMessages.self).lbPerform(body)
        }
    }
    static func run(dark: Bool, _ body: @escaping () -> Void) {
        run(NSAppearance(named: dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua), body)
    }
}
