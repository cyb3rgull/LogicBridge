// LogicBridge: macOS 12/13 additions to the Swift Foundation overlay that Logic Pro 12 imports and that the
// Swift 5.3.3 overlay sources predate. Public names and signatures follow Apple's documented API so that the
// mangled symbol names match; the implementations are written here on top of the Objective-C Foundation.
@_implementationOnly import Darwin

// MARK: URL (macOS 13)
extension URL {
    public enum DirectoryHint {
        case isDirectory
        case notDirectory
        case checkFileSystem
        case inferFromPath
    }

    private static func _lbIsDirectory(_ path: String, _ hint: DirectoryHint, base: URL?) -> Bool {
        switch hint {
        case .isDirectory: return true
        case .notDirectory: return false
        case .inferFromPath: return path.hasSuffix("/")
        case .checkFileSystem:
            var dir: ObjCBool = false
            let full = path.hasPrefix("/") || base == nil ? path : base!.appendingPathComponent(path).path
            return FileManager.default.fileExists(atPath: full, isDirectory: &dir) && dir.boolValue
        }
    }

    public init(filePath path: String, directoryHint: DirectoryHint = .inferFromPath, relativeTo base: URL? = nil) {
        self.init(fileURLWithPath: path, isDirectory: URL._lbIsDirectory(path, directoryHint, base: base), relativeTo: base)
    }

    public func appending<S: StringProtocol>(path: S, directoryHint: DirectoryHint = .inferFromPath) -> URL {
        let p = String(path)
        var hint = directoryHint
        if hint == .checkFileSystem && !isFileURL { hint = .inferFromPath }
        let dir = hint == .checkFileSystem ? URL._lbIsDirectory(self.appendingPathComponent(p).path, hint, base: nil)
                                           : URL._lbIsDirectory(p, hint, base: nil)
        if getenv("LB_TRACE_URL") != nil {
            let r = (self as NSURL).appendingPathComponent(p, isDirectory: dir)
            fputs("LB_URL_APPEND base=\(self.absoluteString) comp=\(p) dir=\(dir) nsurl=\(r?.absoluteString ?? "nil")\n", stderr)
        }
        return appendingPathComponent(p, isDirectory: dir)
    }

    public func appending<S: StringProtocol>(component: S, directoryHint: DirectoryHint = .inferFromPath) -> URL {
        // A single component: "/" inside it is percent-encoded rather than treated as a separator.
        let c = String(component).replacingOccurrences(of: "/", with: "%2F")
        return appending(path: c, directoryHint: directoryHint)
    }

    public func appending<S: StringProtocol>(components: S..., directoryHint: DirectoryHint = .inferFromPath) -> URL {
        var u = self
        for (i, c) in components.enumerated() {
            u = u.appending(component: c, directoryHint: i == components.count - 1 ? directoryHint : .isDirectory)
        }
        return u
    }

    public func path(percentEncoded: Bool = true) -> String {
        if percentEncoded, let c = URLComponents(url: self, resolvingAgainstBaseURL: true) { return c.percentEncodedPath }
        return self.path
    }

    public static var desktopDirectory: URL {
        if let u = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first { return u }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
    }

    // Logic Pro 13 (macOS 13 API): the user-domain directories as static properties, like desktopDirectory above.
    private static func _lbUserDirectory(_ which: FileManager.SearchPathDirectory, _ fallback: String) -> URL {
        if let u = FileManager.default.urls(for: which, in: .userDomainMask).first { return u }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(fallback, isDirectory: true)
    }
    public static var cachesDirectory: URL { return _lbUserDirectory(.cachesDirectory, "Library/Caches") }
    public static var documentsDirectory: URL { return _lbUserDirectory(.documentDirectory, "Documents") }
    public static var applicationSupportDirectory: URL { return _lbUserDirectory(.applicationSupportDirectory, "Library/Application Support") }

    /// The host, percent-encoded or decoded (macOS 13).
    public func host(percentEncoded: Bool = true) -> String? {
        if percentEncoded, let c = URLComponents(url: self, resolvingAgainstBaseURL: true) { return c.percentEncodedHost }
        return self.host
    }

    public mutating func append<S: StringProtocol>(path: S, directoryHint: DirectoryHint = .inferFromPath) {
        self = appending(path: path, directoryHint: directoryHint)
    }
}

// MARK: URLResourceValues (macOS 13)
extension URLResourceValues {
    /// The name of the file system type of the volume (NSURLVolumeTypeNameKey).
    public var volumeTypeName: String? { return allValues[.volumeTypeNameKey] as? String }
}

// MARK: Date (macOS 12)
extension Date {
    public static var now: Date { return Date() }
}

// MARK: Locale.Region / Locale.Language (macOS 13), reduced to the members Logic uses.
extension Locale {
    public struct Region: Hashable {
        public let identifier: String
        public init(_ identifier: String) { self.identifier = identifier }
    }
    public struct LanguageCode: Hashable {
        public let identifier: String
        public init(_ identifier: String) { self.identifier = identifier }
    }
    public struct Script: Hashable {
        public let identifier: String
        public init(_ identifier: String) { self.identifier = identifier }
    }
    public struct Language: Hashable {
        internal let _locale: Locale
        public var region: Locale.Region? {
            return _locale.regionCode.map { Locale.Region($0) }
        }
        public var languageCode: Locale.LanguageCode? { return _locale.languageCode.map { Locale.LanguageCode($0) } }
        public var script: Locale.Script? { return _locale.scriptCode.map { Locale.Script($0) } }
    }
    public var region: Locale.Region? { return regionCode.map { Locale.Region($0) } }
    public var language: Locale.Language { return Locale.Language(_locale: self) }
}

// MARK: String.LocalizationValue / String(localized:) (macOS 12)
extension String {
    public struct LocalizationValue: ExpressibleByStringInterpolation, Equatable {
        internal var _key: String
        internal var _args: [String]
        public init(_ value: String) { _key = value; _args = [] }
        public init(stringLiteral value: String) { _key = value; _args = [] }
        public init(stringInterpolation: StringInterpolation) { _key = stringInterpolation._key; _args = stringInterpolation._args }

        public struct StringInterpolation: StringInterpolationProtocol {
            internal var _key = ""
            internal var _args: [String] = []
            public init(literalCapacity: Int, interpolationCount: Int) { _key.reserveCapacity(literalCapacity) }
            public mutating func appendLiteral(_ literal: String) { _key += literal.replacingOccurrences(of: "%", with: "%%") }
            public mutating func appendInterpolation(_ string: String) { _key += "%@"; _args.append(string) }
        }
    }

    public init(localized keyAndValue: String.LocalizationValue, table: String? = nil, bundle: Bundle? = nil,
                locale: Locale = .current, comment: StaticString? = nil) {
        let b = bundle ?? Bundle.main
        let format = b.localizedString(forKey: keyAndValue._key, value: nil, table: table)
        if keyAndValue._args.isEmpty {
            self = format.replacingOccurrences(of: "%%", with: "%")
        } else {
            self = String(format: format, locale: locale, arguments: keyAndValue._args.map { $0 as NSString })
        }
    }

    // macOS 13 SDK declares this on String itself (the 5.3.3 overlay has it on StringProtocol).
    public func data(using encoding: String.Encoding, allowLossyConversion: Bool = false) -> Data? {
        return (self as NSString).data(using: encoding.rawValue, allowLossyConversion: allowLossyConversion)
    }
}

// MARK: Bundle(__dsoHandle:) — the bundle that contains the image at the given address (#dsohandle).
extension Bundle {
    public convenience init?(__dsoHandle: UnsafeRawPointer) {
        var info = Dl_info()
        guard dladdr(__dsoHandle, &info) != 0, let fname = info.dli_fname else { return nil }
        var url = URL(fileURLWithPath: String(cString: fname)).resolvingSymlinksInPath()
        // .../X.framework/Versions/A/X  or  .../X.app/Contents/MacOS/X  or  .../X.bundle/Contents/MacOS/X
        while url.path != "/" {
            let ext = url.pathExtension
            if ext == "framework" || ext == "app" || ext == "bundle" || ext == "plugin" || ext == "component" { break }
            url.deleteLastPathComponent()
        }
        if url.path == "/" { return nil }
        self.init(url: url)
    }
}
// CGFloat <-> NSNumber bridging comes from the overlay's NSNumber.swift; it mangles as CoreGraphics.CGFloat
// once the CoreFoundation overlay declares CGFloat @_originallyDefinedIn(module: "CoreGraphics").

// MARK: URLSession async data (macOS 12), on top of -dataTaskWithURL:completionHandler: (CFNetwork's NSURLSession).
extension URLSession {
    public func data(from url: URL, delegate: URLSessionTaskDelegate? = nil) async throws -> (Data, URLResponse) {
        return try await withCheckedThrowingContinuation { continuation in
            let task = self.dataTask(with: url) { data, response, error in
                if let error = error { continuation.resume(throwing: error); return }
                guard let response = response else {
                    continuation.resume(throwing: URLError(.badServerResponse)); return
                }
                continuation.resume(returning: (data ?? Data(), response))
            }
            task.resume()
        }
    }
}
