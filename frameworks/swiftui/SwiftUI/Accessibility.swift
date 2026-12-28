// LogicBridge SwiftUI — Accessibility.swift
// The accessibility modifiers. Their values are recorded on the elements; no accessibility tree is published to
// Windows yet (UI Automation), so screen readers do not see them. Layout and drawing are not affected by them.
import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import AppKit

public struct AccessibilityTraits: SetAlgebra, Sendable {
    internal var bits: UInt64
    internal init(bits: UInt64) { self.bits = bits }
    public static let isButton = AccessibilityTraits(bits: 1 << 0)
    public static let isHeader = AccessibilityTraits(bits: 1 << 1)
    public static let isSelected = AccessibilityTraits(bits: 1 << 2)
    public static let isLink = AccessibilityTraits(bits: 1 << 3)
    public static let isSearchField = AccessibilityTraits(bits: 1 << 4)
    public static let isImage = AccessibilityTraits(bits: 1 << 5)
    public static let playsSound = AccessibilityTraits(bits: 1 << 6)
    public static let isKeyboardKey = AccessibilityTraits(bits: 1 << 7)
    public static let isStaticText = AccessibilityTraits(bits: 1 << 8)
    public static let isSummaryElement = AccessibilityTraits(bits: 1 << 9)
    public static let updatesFrequently = AccessibilityTraits(bits: 1 << 10)
    public static let startsMediaSession = AccessibilityTraits(bits: 1 << 11)
    public static let allowsDirectInteraction = AccessibilityTraits(bits: 1 << 12)
    public static let causesPageTurn = AccessibilityTraits(bits: 1 << 13)
    public static let isModal = AccessibilityTraits(bits: 1 << 14)
    public static let isToggle = AccessibilityTraits(bits: 1 << 15)

    public init() { bits = 0 }
    public func union(_ other: AccessibilityTraits) -> AccessibilityTraits { AccessibilityTraits(bits: bits | other.bits) }
    public mutating func formUnion(_ other: AccessibilityTraits) { bits |= other.bits }
    public func intersection(_ other: AccessibilityTraits) -> AccessibilityTraits { AccessibilityTraits(bits: bits & other.bits) }
    public mutating func formIntersection(_ other: AccessibilityTraits) { bits &= other.bits }
    public func symmetricDifference(_ other: AccessibilityTraits) -> AccessibilityTraits { AccessibilityTraits(bits: bits ^ other.bits) }
    public mutating func formSymmetricDifference(_ other: AccessibilityTraits) { bits ^= other.bits }
    public func contains(_ member: AccessibilityTraits) -> Bool { bits & member.bits == member.bits }
    @discardableResult
    public mutating func insert(_ newMember: AccessibilityTraits) -> (inserted: Bool, memberAfterInsert: AccessibilityTraits) {
        let had = contains(newMember)
        bits |= newMember.bits
        return (!had, newMember)
    }
    @discardableResult
    public mutating func remove(_ member: AccessibilityTraits) -> AccessibilityTraits? {
        let had = contains(member)
        bits &= ~member.bits
        return had ? member : nil
    }
    @discardableResult
    public mutating func update(with newMember: AccessibilityTraits) -> AccessibilityTraits? {
        let had = contains(newMember)
        bits |= newMember.bits
        return had ? newMember : nil
    }
    public static func == (a: AccessibilityTraits, b: AccessibilityTraits) -> Bool { a.bits == b.bits }
    public typealias ArrayLiteralElement = AccessibilityTraits
    public typealias Element = AccessibilityTraits
}

public struct AccessibilityChildBehavior: Hashable {
    internal var raw: Int
    public static let ignore = AccessibilityChildBehavior(raw: 0)
    public static let contain = AccessibilityChildBehavior(raw: 1)
    public static let combine = AccessibilityChildBehavior(raw: 2)
}

public struct AccessibilityActionKind: Equatable {
    internal var name: String
    public static let `default` = AccessibilityActionKind(name: "default")
    public static let escape = AccessibilityActionKind(name: "escape")
    public static let magicTap = AccessibilityActionKind(name: "magicTap")
    public init(named name: Text) { self.name = name._string(EnvironmentValues()) }
    internal init(name: String) { self.name = name }
}

/// What the accessibility modifiers of one view say about it.
internal struct _AccessibilityInfo {
    var label: String?
    var hint: String?
    var value: String?
    var inputLabels: [String]?
    var responds: Bool?
    var adjust: ((AccessibilityAdjustmentDirection) -> Void)?
    var identifier: String?
    var hidden: Bool?
    var traits = AccessibilityTraits()
    var sortPriority: Double?
    var actions: [(AccessibilityActionKind, () -> Void)] = []
    /// R526: accessibilityCustomContent entries (key id, label, value, importance).
    var customContent: [(id: String, label: String, value: String?, importance: UInt)] = []
}

internal let _accessibilityTraitID = ObjectIdentifier(_AccessibilityInfo.self)

public struct AccessibilityAttachmentModifier: ViewModifier {
    internal var info = _AccessibilityInfo()
    internal init(_ change: (inout _AccessibilityInfo) -> Void) { change(&info) }
    public typealias Body = Never
}
extension AccessibilityAttachmentModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let elements = content(ctx)
        for element in elements {
            var merged = element.traits[_accessibilityTraitID] as? _AccessibilityInfo ?? _AccessibilityInfo()
            merged.label = info.label ?? merged.label
            merged.value = info.value ?? merged.value
            merged.inputLabels = info.inputLabels ?? merged.inputLabels
            merged.responds = info.responds ?? merged.responds
            merged.adjust = info.adjust ?? merged.adjust
            merged.hint = info.hint ?? merged.hint
            merged.identifier = info.identifier ?? merged.identifier
            merged.hidden = info.hidden ?? merged.hidden
            merged.sortPriority = info.sortPriority ?? merged.sortPriority
            merged.traits.formUnion(info.traits)
            merged.actions += info.actions
            merged.customContent = merged.customContent.filter { entry in !info.customContent.contains { $0.id == entry.id } } + info.customContent
            element.traits[_accessibilityTraitID] = merged
        }
        return elements
    }
}

extension View {
    public func accessibilityLabel(_ label: Text) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        let text = label._string(EnvironmentValues())
        return modifier(AccessibilityAttachmentModifier { $0.label = text })
    }
    public func accessibilityLabel<S: StringProtocol>(_ label: S) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        let text = String(label)
        return modifier(AccessibilityAttachmentModifier { $0.label = text })
    }
    public func accessibilityHint<S: StringProtocol>(_ hint: S) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        let text = String(hint)
        return modifier(AccessibilityAttachmentModifier { $0.hint = text })
    }
    public func accessibilityHidden(_ hidden: Bool) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        modifier(AccessibilityAttachmentModifier { $0.hidden = hidden })
    }
    public func accessibilityAddTraits(_ traits: AccessibilityTraits) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        modifier(AccessibilityAttachmentModifier { $0.traits = traits })
    }
    public func accessibilityIdentifier(_ identifier: String) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        modifier(AccessibilityAttachmentModifier { $0.identifier = identifier })
    }
    public func accessibilitySortPriority(_ sortPriority: Double) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        modifier(AccessibilityAttachmentModifier { $0.sortPriority = sortPriority })
    }
    public func accessibilityElement(children: AccessibilityChildBehavior = .ignore) -> some View {
        modifier(AccessibilityAttachmentModifier { _ in })
    }
    public func accessibilityRepresentation<V: View>(@ViewBuilder representation: () -> V) -> some View {
        // The representation only describes the view to assistive technology; it is never shown.
        modifier(AccessibilityAttachmentModifier { _ in })
    }
}

extension ModifiedContent where Modifier == AccessibilityAttachmentModifier {
    public func accessibilityAction(_ actionKind: AccessibilityActionKind = .default, _ handler: @escaping () -> Void) -> ModifiedContent<Content, Modifier> {
        var copy = self
        copy.modifier.info.actions.append((actionKind, handler))
        return copy
    }
    public func accessibilitySortPriority(_ sortPriority: Double) -> ModifiedContent<Content, Modifier> {
        var copy = self
        copy.modifier.info.sortPriority = sortPriority
        return copy
    }
}

extension ModifiedContent where Modifier == AccessibilityAttachmentModifier {
    private func updatingAccessibility(_ change: (inout _AccessibilityInfo) -> Void) -> Self {
        var copy = self
        change(&copy.modifier.info)
        return copy
    }
    public func accessibilityInputLabels(_ labels: [Text]) -> Self {
        let env = EnvironmentValues()
        return updatingAccessibility { info in info.inputLabels = labels.map { $0._string(env) } }
    }
    public func accessibility(label: Text) -> Self { accessibilityLabel(label) }
    public func accessibility(value: Text) -> Self { accessibilityValue(value) }
    public func accessibilityLabel(_ label: LocalizedStringKey) -> Self { accessibilityLabel(Text(label)) }
    public func accessibilityValue(_ value: LocalizedStringKey) -> Self { accessibilityValue(Text(value)) }
    public func accessibilityHidden(_ hidden: Bool) -> Self { updatingAccessibility { $0.hidden = hidden } }
    public func accessibilityIdentifier(_ identifier: String) -> Self { updatingAccessibility { $0.identifier = identifier } }
    public func accessibilityRespondsToUserInteraction(_ responds: Bool = true) -> Self {
        updatingAccessibility { $0.responds = responds }
    }
    public func accessibilityAdjustableAction(_ action: @escaping (AccessibilityAdjustmentDirection) -> Void) -> Self {
        updatingAccessibility { $0.adjust = action }
    }
    public func accessibilityAction(named name: Text, _ handler: @escaping () -> Void) -> Self {
        accessibilityAction(AccessibilityActionKind(named: name), handler)
    }
    public func accessibilityAction(named name: LocalizedStringKey, _ handler: @escaping () -> Void) -> Self {
        accessibilityAction(named: Text(name), handler)
    }
}
