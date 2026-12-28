// LogicBridge SwiftUI — Timeline.swift
// Views that change by themselves: TimelineView (redrawn on a schedule) and AsyncImage (loads an image from a URL),
// and ImageRenderer (draws a view into an NSImage). Interface as Apple's; behaviour on this module's engine.
import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import AppKit
import Combine

// MARK: - Timeline schedules

public enum TimelineScheduleMode {
    case normal
    case lowFrequency
}

public protocol TimelineSchedule {
    typealias Mode = TimelineScheduleMode
    associatedtype Entries: Sequence where Entries.Element == Date
    func entries(from startDate: Date, mode: Self.Mode) -> Self.Entries
}

public struct PeriodicTimelineSchedule: TimelineSchedule {
    internal var start: Date
    internal var interval: TimeInterval
    public struct Entries: Sequence, IteratorProtocol {
        internal var upcoming: Date
        internal let interval: TimeInterval
        public mutating func next() -> Date? {
            let current = upcoming
            upcoming = upcoming.addingTimeInterval(interval)
            return current
        }
    }
    public init(from startDate: Date, by interval: TimeInterval) {
        start = startDate
        self.interval = max(interval, 0.001)
    }
    public func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries {
        // The first entry is the latest one at or before startDate, then every interval.
        let steps = max(0, (startDate.timeIntervalSince(start) / interval).rounded(.down))
        return Entries(upcoming: start.addingTimeInterval(steps * interval), interval: interval)
    }
}

public struct EveryMinuteTimelineSchedule: TimelineSchedule {
    public struct Entries: Sequence, IteratorProtocol {
        internal var upcoming: Date
        public mutating func next() -> Date? {
            let current = upcoming
            upcoming = upcoming.addingTimeInterval(60)
            return current
        }
    }
    public init() {}
    public func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries {
        let seconds = (startDate.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60
        return Entries(upcoming: Date(timeIntervalSinceReferenceDate: seconds))
    }
}

extension TimelineSchedule where Self == PeriodicTimelineSchedule {
    public static func periodic(from startDate: Date, by interval: TimeInterval) -> PeriodicTimelineSchedule {
        PeriodicTimelineSchedule(from: startDate, by: interval)
    }
}
extension TimelineSchedule where Self == EveryMinuteTimelineSchedule {
    public static var everyMinute: EveryMinuteTimelineSchedule { EveryMinuteTimelineSchedule() }
}

// MARK: - TimelineView

public struct TimelineView<Schedule: TimelineSchedule, Content> {
    public struct Context {
        public enum Cadence: Comparable {
            case live
            case seconds
            case minutes
        }
        public let date: Date
        public let cadence: Cadence
    }
    internal var schedule: Schedule
    internal var content: (Context) -> Content
}

extension TimelineView: View where Content: View {
    public init(_ schedule: Schedule, @ViewBuilder content: @escaping (Context) -> Content) {
        self.schedule = schedule
        self.content = content
    }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}

/// The timer that brings a timeline view back at its schedule's next date.
internal final class _TimelineSlot {
    var timer: Timer?
    var due: Date?
    deinit { timer?.invalidate() }
}

extension TimelineView: _PrimitiveView where Content: View {
    func _resolve(_ ctx: _Context) -> [_Element] {
        // Its dates concern only what it shows.
        if let node = ctx.host.block(ctx, make: { resolveNow($0) }) { return node.shown }
        return resolveNow(ctx)
    }
    private func resolveNow(_ ctx: _Context) -> [_Element] {
        let now = Date()
        var current = now
        var next: Date?
        var iterator = schedule.entries(from: now, mode: .normal).makeIterator()
        var steps = 0
        while let date = iterator.next(), steps < 100_000 {
            steps += 1
            if date > now { next = date; break }
            current = date
        }
        let slot: _TimelineSlot = ctx.host.slot(ctx.path.appending(-5200)) { _TimelineSlot() }
        if let next = next, slot.due != next {
            slot.timer?.invalidate()
            slot.due = next
            let host = ctx.host, path = ctx.path
            let timer = Timer(fire: next, interval: 0, repeats: false) { [host = host.ref] _ in host.target?.invalidate(path) }
            RunLoop.main.add(timer, forMode: .common)
            slot.timer = timer
        }
        let interval = next.map { $0.timeIntervalSince(current) } ?? 60
        let cadence: Context.Cadence = interval >= 60 ? .minutes : (interval >= 1 ? .seconds : .live)
        return _resolveView(content(Context(date: current, cadence: cadence)), ctx.child(0))
    }
}

// MARK: - AsyncImage

public enum AsyncImagePhase {
    case empty
    case success(Image)
    case failure(Error)
    public var image: Image? {
        if case .success(let image) = self { return image }
        return nil
    }
    public var error: Error? {
        if case .failure(let error) = self { return error }
        return nil
    }
}

internal struct _AsyncImageError: Error, CustomStringConvertible {
    let description: String
}

/// What an AsyncImage has loaded for which URL.
internal final class _AsyncImageSlot {
    var url: URL?
    var phase: AsyncImagePhase = .empty
    var task: URLSessionDataTask?
    deinit { task?.cancel() }
}

public struct AsyncImage<Content: View>: View {
    internal var url: URL?
    internal var scale: CGFloat
    internal var transaction: Transaction
    internal var content: (AsyncImagePhase) -> Content
    public init(url: URL?, scale: CGFloat = 1, transaction: Transaction = Transaction(),
                @ViewBuilder content: @escaping (AsyncImagePhase) -> Content) {
        self.url = url
        self.scale = scale
        self.transaction = transaction
        self.content = content
    }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}

extension AsyncImage: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        let slot: _AsyncImageSlot = ctx.host.slot(ctx.path.appending(-5300)) { _AsyncImageSlot() }
        if slot.url != url {
            slot.task?.cancel()
            slot.task = nil
            slot.url = url
            slot.phase = .empty
            if let url = url { load(url, into: slot, host: ctx.host, path: ctx.path) }
        }
        return _resolveView(content(slot.phase), ctx.child(0))
    }

    private func load(_ url: URL, into slot: _AsyncImageSlot, host: _Host, path: _Path) {
        let scale = self.scale
        let finish: (Data?, Error?) -> Void = { [weak slot, host = host.ref] data, error in
            DispatchQueue.main.async {
                guard let slot = slot, slot.url == url else { return }
                if let data = data, let image = NSImage(data: data) {
                    if scale != 1 {
                        let size = image.size
                        image.size = NSSize(width: size.width / scale, height: size.height / scale)
                    }
                    slot.phase = .success(Image(nsImage: image))
                } else {
                    slot.phase = .failure(error ?? _AsyncImageError(description: "the data at \(url) is not an image"))
                }
                slot.task = nil
                host.target?.invalidate(path)
            }
        }
        if url.isFileURL {
            DispatchQueue.global().async {
                do { finish(try Data(contentsOf: url), nil) } catch { finish(nil, error) }
            }
            return
        }
        let task = URLSession.shared.dataTask(with: url) { data, response, error in
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                finish(nil, _AsyncImageError(description: "HTTP status \(http.statusCode) for \(url)"))
                return
            }
            finish(data, error)
        }
        slot.task = task
        task.resume()
    }
}

// MARK: - ImageRenderer

public final class ImageRenderer<Content: View>: ObservableObject {
    public var content: Content { didSet { objectWillChange.send() } }
    public var scale: CGFloat = 1 { didSet { objectWillChange.send() } }
    public var proposedSize: ProposedViewSize = .unspecified { didSet { objectWillChange.send() } }
    public var isOpaque: Bool = false

    public init(content view: Content) { content = view }

    /// Resolves and lays the view out once, then draws it whenever the image is drawn (AppKit asks with a flipped
    /// context, which is how this module draws).
    public var nsImage: NSImage? {
        let host = _Host()
        let ctx = _Context(env: host.baseEnvironment, path: _Path(), host: host)
        let root = _single(_resolveView(content, ctx))
        let size = root.sizeThatFits(_Proposal(width: proposedSize.width, height: proposedSize.height))
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return nil }
        root.place(in: _rect(0, 0, size.width, size.height))
        let image = NSImage(size: size, flipped: true) { _ in
            withExtendedLifetime(host) { _DrawContext().draw(root) }
            return true
        }
        return image
    }
}
