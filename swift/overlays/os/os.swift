// LogicBridge: Swift `os` overlay, reduced to the API Logic Pro 12 imports (libswiftos.dylib).
// Public names and signatures follow Apple's documented API (mangled names must match); implementations are ours.
@_exported import os // Clang module (os/log.h, os/signpost.h, os/lock.h)
import Darwin

// MARK: OSLog (= OS_os_log)
extension OSLog {
    public static let disabled: OSLog = OSLog.__lbMake(nil, nil, false)
    public static let `default`: OSLog = OSLog.__lbMake(nil, nil, true)

    public convenience init(subsystem: String, category: String) {
        self.init()
        __lbConfigure(subsystem, category)
    }

    /// Signposts are recorded by Instruments; nothing collects them here.
    public var signpostsEnabled: Bool { return false }

    internal static func __lbMake(_ s: String?, _ c: String?, _ enabled: Bool) -> OSLog {
        let log = OSLog()
        log.__lbConfigure(s ?? "", c ?? "")
        if !enabled { log.__lbDisable() }
        return log
    }
}

extension OSLog {
    /// The predefined log categories that Instruments gives a meaning to (points of interest, dynamic tracing).
    public struct Category: Sendable {
        public let rawValue: String
        public static let pointsOfInterest = Category(rawValue: "PointsOfInterest")
        public static let dynamicTracing = Category(rawValue: "DynamicTracing")
        public static let dynamicStackTracing = Category(rawValue: "DynamicStackTracing")
    }

    public convenience init(subsystem: String, category: Category) {
        self.init(subsystem: subsystem, category: category.rawValue)
    }
}

// MARK: os_log_type_t / os_signpost_type_t
extension os_log_type_t {
    public static var `default`: os_log_type_t { return os_log_type_t(rawValue: 0x00) }
    public static var info: os_log_type_t { return os_log_type_t(rawValue: 0x01) }
    public static var debug: os_log_type_t { return os_log_type_t(rawValue: 0x02) }
    public static var error: os_log_type_t { return os_log_type_t(rawValue: 0x10) }
    public static var fault: os_log_type_t { return os_log_type_t(rawValue: 0x11) }
}
extension os_signpost_type_t {
    public static var event: os_signpost_type_t { return os_signpost_type_t(rawValue: 0x00) }
    public static var begin: os_signpost_type_t { return os_signpost_type_t(rawValue: 0x01) }
    public static var end: os_signpost_type_t { return os_signpost_type_t(rawValue: 0x02) }
}

// MARK: os_log(_:dso:log:_:_:) — printf-style message; error and fault go to stderr like the host's _os_log_impl.
public func os_log(_ type: os_log_type_t, dso: UnsafeRawPointer = #dsohandle, log: OSLog = .default,
                   _ message: StaticString, _ args: CVarArg...) {
    guard log.__lbEnabled, type.rawValue >= 0x10 else { return }
    // Privacy annotations ("%{public}s") are not printf syntax; drop the braces' contents.
    var format = ""
    var skipping = false
    for ch in message.withUTF8Buffer({ String(decoding: $0, as: UTF8.self) }) {
        if ch == "{" { skipping = true; continue }
        if ch == "}" && skipping { skipping = false; continue }
        if !skipping { format.append(ch) }
    }
    var buffer = [CChar](repeating: 0, count: 2048)
    _ = withVaList(args) { vsnprintf(&buffer, buffer.count, format, $0) }
    fputs("os_log[\(type.rawValue == 0x11 ? "fault" : "error")]: \(String(cString: buffer))\n", stderr)
}

// MARK: Logger (macOS 11)
public struct Logger {
    public let logObject: OSLog
    public init() { self.logObject = .default }
    public init(_ logObj: OSLog) { self.logObject = logObj }
    public init(subsystem: String, category: String) { self.logObject = OSLog(subsystem: subsystem, category: category) }
}

// MARK: Signposts (macOS 12)
public struct OSSignpostID {
    public let rawValue: UInt64
    public init(_ value: UInt64) { rawValue = value }
    public init(log: OSLog) { rawValue = UInt64(UInt(bitPattern: ObjectIdentifier(log).hashValue)) &+ OSSignpostID.__next() }
    public static var exclusive: OSSignpostID { return OSSignpostID(0xEEEEB0B5B2B2EEEE) }
    public static var invalid: OSSignpostID { return OSSignpostID(~0) }
    public static var null: OSSignpostID { return OSSignpostID(0) }
    private static var __counter: UInt64 = 0
    private static func __next() -> UInt64 { __counter &+= 1; return __counter }
}

public enum OSSignpostError: Error {
    case noError     // LogicBridge: the "no error" result of checkForErrorAndConsumeState
    case doubleEnd
}

public final class OSSignpostIntervalState {
    public let signpostID: OSSignpostID
    internal var isOpen: Bool
    public init(id: OSSignpostID, isOpen: Bool) { self.signpostID = id; self.isOpen = isOpen }
}

/// Ends the interval once; a second end is reported as `.doubleEnd`.
public func checkForErrorAndConsumeState(state: OSSignpostIntervalState) -> OSSignpostError {
    if !state.isOpen { return .doubleEnd }
    state.isOpen = false
    return .noError
}

public struct OSSignposter {
    public let logHandle: OSLog
    public init(logger: Logger) { logHandle = logger.logObject }
    public init(subsystem: String, category: String) { logHandle = OSLog(subsystem: subsystem, category: category) }
    public init(logHandle: OSLog) { self.logHandle = logHandle }
    public init(subsystem: String, category: OSLog.Category) { logHandle = OSLog(subsystem: subsystem, category: category) }
    public static var disabled: OSSignposter { return OSSignposter(logHandle: .disabled) }
    public var isEnabled: Bool { return logHandle.signpostsEnabled }
}

// MARK: OSAllocatedUnfairLock (macOS 13) — Apple's layout: one ManagedBuffer holding the state and an os_unfair_lock.
@frozen
public struct OSAllocatedUnfairLock<State>: @unchecked Sendable {
    @usableFromInline
    let __lock: ManagedBuffer<State, os_unfair_lock>

    public init(initialState: State) {
        __lock = ManagedBuffer<State, os_unfair_lock>.create(minimumCapacity: 1) { buffer in
            buffer.withUnsafeMutablePointerToElements { $0.initialize(to: os_unfair_lock()) }
            return initialState
        }
    }

    public func withLock<R>(_ body: (inout State) throws -> R) rethrows -> R {
        return try __lock.withUnsafeMutablePointers { header, lock in
            os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }
            return try body(&header.pointee)
        }
    }

    public func lock() { __lock.withUnsafeMutablePointerToElements { os_unfair_lock_lock($0) } }
    public func unlock() { __lock.withUnsafeMutablePointerToElements { os_unfair_lock_unlock($0) } }
}
extension OSAllocatedUnfairLock where State == () {
    public init() { self.init(initialState: ()) }
}
