// LogicBridge: SwiftUI's part of the asset-symbol and #Preview support (the types are DeveloperToolsSupport's).
// Color(.name) / Image(.name) are what Xcode's generated asset symbols call; they are the same lookups as
// Color(_:bundle:) / Image(_:bundle:), i.e. the bundle's own asset catalog.
import Foundation
import DeveloperToolsSupport

extension Color {
    public init(_ resource: DeveloperToolsSupport.ColorResource) {
        self.init(resource.name, bundle: resource.bundle)
    }
}

extension Image {
    public init(_ resource: DeveloperToolsSupport.ImageResource) {
        self.init(resource.name, bundle: resource.bundle)
    }
}

extension DeveloperToolsSupport.Preview {
    // What `#Preview("name", traits: …) { view }` expands to. Only Xcode's preview agent ever evaluates the body.
    public init(_ name: String? = nil, traits: DeveloperToolsSupport.PreviewTrait<DeveloperToolsSupport.Preview.ViewTraits>...,
                body: @escaping @MainActor () -> any View) {
        self.init(name: name, traits: traits, body: body)
    }
}
