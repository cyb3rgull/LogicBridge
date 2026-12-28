// LogicBridge: Swift overlay of UniformTypeIdentifiers (/usr/lib/swift/libswiftUniformTypeIdentifiers.dylib).
// The value type UTType over the framework's Objective-C class (UTTypeReference in Swift); public names and
// signatures follow Apple's documented API so the mangled names match.
@_exported import UniformTypeIdentifiers
import Foundation

public struct UTType: @unchecked Sendable {
    internal let reference: UTTypeReference
    internal init(reference: UTTypeReference) { self.reference = reference }

    /// The type with this identifier, if the system knows it.
    public init?(_ identifier: String) {
        guard let found = UTTypeReference(identifier) else { return nil }
        reference = found
    }
    /// A type the calling app declares and owns.
    public init(exportedAs identifier: String, conformingTo parentType: UTType? = nil) {
        if let parent = parentType {
            reference = UTTypeReference(exportedAs: identifier, conformingTo: parent.reference)
        } else {
            reference = UTTypeReference(exportedAs: identifier)
        }
    }

    public var identifier: String { reference.identifier }
    public var preferredFilenameExtension: String? { reference.preferredFilenameExtension }
    public var preferredMIMEType: String? { reference.preferredMIMEType }
    public var localizedDescription: String? { reference.localizedDescription }
    public func conforms(to type: UTType) -> Bool { reference.conforms(to: type.reference) }

    public static var item: UTType { UTType(reference: UTTypeItem) }
    public static var data: UTType { UTType(reference: UTTypeData) }
    public static var directory: UTType { UTType(reference: UTTypeDirectory) }
    public static var folder: UTType { UTType(reference: UTTypeFolder) }
    public static var fileURL: UTType { UTType(reference: UTTypeFileURL) }
    public static var url: UTType { UTType(reference: UTTypeURL) }
    public static var text: UTType { UTType(reference: UTTypeText) }
    public static var plainText: UTType { UTType(reference: UTTypePlainText) }
    public static var audio: UTType { UTType(reference: UTTypeAudio) }
    public static var aiff: UTType { UTType(reference: UTTypeAIFF) }
    public static var wav: UTType { UTType(reference: UTTypeWAV) }
    public static var mp3: UTType { UTType(reference: UTTypeMP3) }
    public static var mpeg4Audio: UTType { UTType(reference: UTTypeMPEG4Audio) }
    public static var midi: UTType { UTType(reference: UTTypeMIDI) }
    public static var image: UTType { UTType(reference: UTTypeImage) }
}

extension UTType: Hashable {
    public static func == (lhs: UTType, rhs: UTType) -> Bool { lhs.reference.isEqual(rhs.reference) }
    public func hash(into hasher: inout Hasher) { hasher.combine(reference.hash) }
}

extension UTType: CustomStringConvertible {
    public var description: String { identifier }
}

extension UTType: _ObjectiveCBridgeable {
    public func _bridgeToObjectiveC() -> UTTypeReference { reference }
    public static func _forceBridgeFromObjectiveC(_ source: UTTypeReference, result: inout UTType?) {
        result = UTType(reference: source)
    }
    public static func _conditionallyBridgeFromObjectiveC(_ source: UTTypeReference, result: inout UTType?) -> Bool {
        result = UTType(reference: source)
        return true
    }
    public static func _unconditionallyBridgeFromObjectiveC(_ source: UTTypeReference?) -> UTType {
        UTType(reference: source!)
    }
}
