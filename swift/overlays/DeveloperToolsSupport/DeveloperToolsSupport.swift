// LogicBridge: DeveloperToolsSupport.framework, the part Logic Pro 12.3.1 and its frameworks import: the resource
// values that asset-catalog symbols compile to (ColorResource, ImageResource) and the declarations Xcode's #Preview macro
// expands to (PreviewRegistry, Preview, PreviewTrait). Previews are only ever built by Xcode; here the types exist so that
// the conformances the macro generated resolve. The names and signatures are taken from Logic's imports.
import Foundation

public struct ColorResource: Hashable, Sendable {
  public let name: String
  public let bundle: Bundle
  public init(name: String, bundle: Bundle) { self.name = name; self.bundle = bundle }
  public static func == (a: ColorResource, b: ColorResource) -> Bool { return a.name == b.name && a.bundle === b.bundle }
  public func hash(into hasher: inout Hasher) { hasher.combine(name); hasher.combine(ObjectIdentifier(bundle)) }
}

public struct ImageResource: Hashable, Sendable {
  public let name: String
  public let bundle: Bundle
  public init(name: String, bundle: Bundle) { self.name = name; self.bundle = bundle }
  public static func == (a: ImageResource, b: ImageResource) -> Bool { return a.name == b.name && a.bundle === b.bundle }
  public func hash(into hasher: inout Hasher) { hasher.combine(name); hasher.combine(ObjectIdentifier(bundle)) }
}

/// What a `#Preview` describes. Nothing in a running app builds or shows one.
public struct Preview {
  public enum ViewTraits {
    case sizeThatFitsLayout
    case fixedLayout(width: Double, height: Double)
    case other
  }
  public let name: String?
  public let traits: [PreviewTrait<ViewTraits>]
  public let body: Any
  public init(name: String?, traits: [PreviewTrait<ViewTraits>], body: Any) { self.name = name; self.traits = traits; self.body = body }
}

public struct PreviewTrait<T> {
  public let value: T
  public init(value: T) { self.value = value }
}

extension PreviewTrait where T == Preview.ViewTraits {
  public static var sizeThatFitsLayout: PreviewTrait<Preview.ViewTraits> { return PreviewTrait(value: .sizeThatFitsLayout) }
}

public protocol PreviewRegistry {
  static var fileID: String { get }
  static var line: Int { get }
  static var column: Int { get }
  static func makePreview() throws -> Preview
  static var preview: Preview { get }
}

extension PreviewRegistry {
  public static var preview: Preview {
    // makePreview() is what the macro implements; a registry whose preview cannot be built has an empty one
    return (try? makePreview()) ?? Preview(name: nil, traits: [], body: ())
  }
}
