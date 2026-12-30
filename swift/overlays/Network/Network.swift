// LogicBridge: the part of Apple's Network framework (Swift API) that Logic Pro 12 imports: NWPathMonitor/NWPath.
// Signatures as documented by Apple. The path is the host's: Windows' network connectivity hint, read through the
// host export lbnet_connectivity (runtime/lb_net.hpp). Like Apple's, the monitor delivers the current path once after
// start and again whenever it changes (Windows is asked every few seconds).
import Dispatch
#if canImport(Darwin)
import Darwin
#endif

@_silgen_name("lbnet_connectivity")
internal func _lbnetConnectivity() -> UInt32

public struct NWPath: Equatable {
    public enum Status: Equatable, Hashable {
        case satisfied
        case unsatisfied
        case requiresConnection
    }
    public let status: Status
    public let isExpensive: Bool
    public let isConstrained: Bool
    internal init(status: Status, isExpensive: Bool = false, isConstrained: Bool = false) {
        self.status = status
        self.isExpensive = isExpensive
        self.isConstrained = isConstrained
    }

    /// The path Windows reports now.
    internal static func current() -> NWPath {
        let hint = _lbnetConnectivity()
        if getenv("LB_TRACE_NET") != nil {
            fputs("LB_NWPATH connectivity hint 0x\(String(hint, radix: 16))\n", stderr)
        }
        let level = hint & 0xff, cost = (hint >> 8) & 0xff
        let expensive = cost == 3 || (hint >> 16) & 0x7 != 0     // variable cost, near or over a data limit, roaming
        switch level {
        case 3: return NWPath(status: .satisfied, isExpensive: expensive)
        case 4: return NWPath(status: .satisfied, isExpensive: expensive, isConstrained: true)
        case 1, 2: return NWPath(status: .unsatisfied)
        default:
            // Windows gives no hint (older systems, or a hidden network): the transport finds out per request.
            return NWPath(status: .satisfied)
        }
    }
}

public final class NWPathMonitor {
    private var handler: ((NWPath) -> Void)?
    private var queue: DispatchQueue?
    private var cancelled = false
    private var last: NWPath?
    private var timer: DispatchSourceTimer?
    private let lock = DispatchQueue(label: "LogicBridge.NWPathMonitor")

    public init() {}

    public var pathUpdateHandler: ((NWPath) -> Void)? {
        get { return lock.sync { handler } }
        set { lock.sync { handler = newValue } }
    }

    public var currentPath: NWPath { return NWPath.current() }

    private func deliver(always: Bool) {
        let path = NWPath.current()
        let (h, q, dead, changed): (((NWPath) -> Void)?, DispatchQueue?, Bool, Bool) = lock.sync {
            let changed = always || last != path
            last = path
            return (handler, queue, cancelled, changed)
        }
        guard !dead, changed, let queue = q else { return }
        queue.async { h?(path) }
    }

    public func start(queue: DispatchQueue) {
        lock.sync { self.queue = queue }
        let timer = DispatchSource.makeTimerSource(queue: lock)
        timer.schedule(deadline: .now() + .seconds(3), repeating: .seconds(3))
        timer.setEventHandler { [weak self] in
            guard let self = self else { return }
            DispatchQueue.global().async { self.deliver(always: false) }
        }
        lock.sync { self.timer = timer }
        timer.resume()
        DispatchQueue.global().async { [weak self] in self?.deliver(always: true) }
    }

    public func cancel() {
        lock.sync {
            cancelled = true
            handler = nil
            timer?.cancel()
            timer = nil
        }
    }
}
