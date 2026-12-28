// LogicBridge: Objective-C pieces of Apple's Foundation that the Darwin build of swift-foundation's AttributedString
// (work/swift-overlay-gen/FoundationAS, FOUNDATION_FRAMEWORK) refers to and that darling-foundation lacks.
@_spi(Reflection) import Swift
import ObjectiveC

/// The value of NSAttributedString's localized number format attribute (macOS 15). Apple's class is private; its only
/// rule is "automatic". Immutable, so copies are the object itself.
@objc(__NSLocalizedNumberFormatRule)
public final class __NSLocalizedNumberFormatRule: NSObject, NSSecureCoding, NSCopying {
    public static var supportsSecureCoding: Bool { true }
    @objc public class func automatic() -> __NSLocalizedNumberFormatRule { __NSLocalizedNumberFormatRule() }
    public override init() { super.init() }
    public init?(coder: NSCoder) { super.init() }
    public func encode(with coder: NSCoder) {}
    public func copy(with zone: NSZone? = nil) -> Any { self }
    public override func isEqual(_ object: Any?) -> Bool { object is __NSLocalizedNumberFormatRule }
    public override var hash: Int { 0x4c4e4652 }
}

// Attribute names Apple's Foundation declares and the SDK headers here do not (yet); used by swift-foundation's
// FoundationAttributes. The raw values are Apple's attribute names.
extension NSAttributedString.Key {
    internal static let localizedNumberFormat = NSAttributedString.Key(rawValue: "NSLocalizedNumberFormat")
}

// Substring._range(of:options:) of swift-foundation (String+Comparison.swift, its own Unicode comparison engine),
// used by AttributedString's range(of:options:locale:). Here the overlay's String.range(of:options:) (NSString's
// search, same CompareOptions semantics) is used and the result mapped back onto the substring's indices.
extension Substring {
    func _range(of strToFind: Substring, options: String.CompareOptions) throws -> Range<Index>? {
        let haystack = String(self)
        guard let found = haystack.range(of: String(strToFind), options: options) else { return nil }
        let lower = utf8.index(startIndex, offsetBy: haystack.utf8.distance(from: haystack.startIndex, to: found.lowerBound))
        let upper = utf8.index(lower, offsetBy: haystack.utf8.distance(from: found.lowerBound, to: found.upperBound))
        return lower ..< upper
    }
}

// UTF8.CodeUnit constants of swift-foundation (String+Comparison.swift), used by StringBlocks.swift.
extension UTF8.CodeUnit {
    static let newline: Self = 0x0A
    static let carriageReturn: Self = 0x0D
}

// Apple's Foundation overlay gives the imported NS_OPTIONS type these conformances (AttributedString needs
// Hashable/Codable attribute values); both come from the RawRepresentable defaults over NSUInteger.
@available(macOS 12, iOS 15, tvOS 15, watchOS 8, *)
extension InlinePresentationIntent: Hashable, Codable {}

@_silgen_name("_dyld_image_count") internal func _lb_dyld_image_count() -> UInt32

// Stand-in for ReflectionInternal.Type as used by AttributeScope.swift: identity of a metatype plus the types of its
// stored fields, read with the standard library's field reflection (_forEachField, the Mirror machinery).
internal struct _LBReflectedType: Hashable {
    struct Field { let type: _LBReflectedType }
    let swiftType: Any.Type
    init(_ type: Any.Type) { swiftType = type }
    var fields: [Field] {
        var out: [Field] = []
        _ = _forEachField(of: swiftType) { _, _, fieldType, _ in
            out.append(Field(type: _LBReflectedType(fieldType)))
            return true
        }
        return out
    }
    static func == (a: Self, b: Self) -> Bool { ObjectIdentifier(a.swiftType) == ObjectIdentifier(b.swiftType) }
    func hash(into h: inout Hasher) { h.combine(ObjectIdentifier(swiftType)) }
}
