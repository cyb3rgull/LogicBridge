// LogicBridge: Publishers.Merge, Merge3, MergeMany and CombineLatest, which OpenCombine (1c6f02c) does not provide.
// Public API as in Apple's Combine (names/generic signatures determine the mangled symbols Logic imports).

extension Publishers {
    /// Republishes every element from all upstreams; finishes when all upstreams finished, fails on the first failure.
    public struct MergeMany<Upstream: Publisher>: Publisher {
        public typealias Output = Upstream.Output
        public typealias Failure = Upstream.Failure
        public let publishers: [Upstream]

        public init(_ upstream: Upstream...) { publishers = upstream }
        public init<S: Swift.Sequence>(_ upstream: S) where Upstream == S.Element { publishers = Array(upstream) }

        public func receive<S: Subscriber>(subscriber: S) where Failure == S.Failure, Output == S.Input {
            Publishers.Sequence<[Upstream], Failure>(sequence: publishers)
                .flatMap { $0 }
                .subscribe(subscriber)
        }

        public func merge(with other: Upstream) -> MergeMany<Upstream> {
            return MergeMany(publishers + [other])
        }
    }

    public struct Merge<A: Publisher, B: Publisher>: Publisher
        where A.Failure == B.Failure, A.Output == B.Output {
        public typealias Output = A.Output
        public typealias Failure = A.Failure
        public let a: A
        public let b: B
        public init(_ a: A, _ b: B) { self.a = a; self.b = b }
        public func receive<S: Subscriber>(subscriber: S) where Failure == S.Failure, Output == S.Input {
            MergeMany<AnyPublisher<Output, Failure>>([a.eraseToAnyPublisher(), b.eraseToAnyPublisher()]).subscribe(subscriber)
        }
    }

    public struct Merge3<A: Publisher, B: Publisher, C: Publisher>: Publisher
        where A.Failure == B.Failure, A.Output == B.Output, B.Failure == C.Failure, B.Output == C.Output {
        public typealias Output = A.Output
        public typealias Failure = A.Failure
        public let a: A
        public let b: B
        public let c: C
        public init(_ a: A, _ b: B, _ c: C) { self.a = a; self.b = b; self.c = c }
        public func receive<S: Subscriber>(subscriber: S) where Failure == S.Failure, Output == S.Input {
            MergeMany<AnyPublisher<Output, Failure>>([a.eraseToAnyPublisher(), b.eraseToAnyPublisher(), c.eraseToAnyPublisher()]).subscribe(subscriber)
        }
    }

    /// Publishes a tuple of the latest values of both upstreams once each has produced a value.
    public struct CombineLatest<A: Publisher, B: Publisher>: Publisher where A.Failure == B.Failure {
        public typealias Output = (A.Output, B.Output)
        public typealias Failure = A.Failure
        public let a: A
        public let b: B
        public init(_ a: A, _ b: B) { self.a = a; self.b = b }
        public func receive<S: Subscriber>(subscriber: S) where Failure == S.Failure, Output == S.Input {
            let inner = LBCombineLatestInner<A.Output, B.Output, Failure, S>(downstream: subscriber)
            subscriber.receive(subscription: inner)
            a.subscribe(LBCombineLatestSide(inner, index: 0, wrap: { .first($0) }))
            b.subscribe(LBCombineLatestSide(inner, index: 1, wrap: { .second($0) }))
        }
    }
}

extension Publishers.Merge: Equatable where A: Equatable, B: Equatable {}
extension Publishers.Merge3: Equatable where A: Equatable, B: Equatable, C: Equatable {}
extension Publishers.MergeMany: Equatable where Upstream: Equatable {}

extension Publisher {
    public func merge<P: Publisher>(with other: P) -> Publishers.Merge<Self, P>
        where Failure == P.Failure, Output == P.Output {
        return Publishers.Merge(self, other)
    }
    public func merge(with other: Self) -> Publishers.MergeMany<Self> {
        return Publishers.MergeMany(self, other)
    }
    public func combineLatest<P: Publisher>(_ other: P) -> Publishers.CombineLatest<Self, P> where Failure == P.Failure {
        return Publishers.CombineLatest(self, other)
    }
}

// MARK: CombineLatest machinery
private enum LBEither<X, Y> { case first(X); case second(Y) }

private final class LBCombineLatestInner<X, Y, Failure: Error, Downstream: Subscriber>: Subscription
    where Downstream.Input == (X, Y), Downstream.Failure == Failure {
    private let lock = UnfairLock.allocate()
    private var downstream: Downstream?
    private var latestX: X?
    private var latestY: Y?
    private var demand = Subscribers.Demand.none
    private var pendingValue = false
    private var finishedCount = 0
    private var upstreams: [Subscription?] = [nil, nil]

    init(downstream: Downstream) { self.downstream = downstream }
    deinit { lock.deallocate() }

    func attach(_ s: Subscription, index: Int) {
        lock.lock()
        let cancelled = downstream == nil
        if !cancelled { upstreams[index] = s }
        lock.unlock()
        if cancelled { s.cancel() } else { s.request(.unlimited) }
    }

    func receive(_ value: LBEither<X, Y>) {
        lock.lock()
        switch value { case .first(let x): latestX = x; case .second(let y): latestY = y }
        guard let x = latestX, let y = latestY, let ds = downstream else { lock.unlock(); return }
        guard demand > 0 else { pendingValue = true; lock.unlock(); return }
        demand -= 1
        pendingValue = false
        lock.unlock()
        let more = ds.receive((x, y))
        if more > 0 { lock.lock(); demand += more; lock.unlock() }
    }

    func receive(completion: Subscribers.Completion<Failure>) {
        lock.lock()
        guard let ds = downstream else { lock.unlock(); return }
        if case .finished = completion {
            finishedCount += 1
            if finishedCount < 2 { lock.unlock(); return }
        }
        downstream = nil
        let others = upstreams; upstreams = [nil, nil]
        lock.unlock()
        if case .failure = completion { others.forEach { $0?.cancel() } }
        ds.receive(completion: completion)
    }

    func request(_ d: Subscribers.Demand) {
        lock.lock()
        demand += d
        guard pendingValue, demand > 0, let x = latestX, let y = latestY, let ds = downstream else { lock.unlock(); return }
        pendingValue = false
        demand -= 1
        lock.unlock()
        let more = ds.receive((x, y))
        if more > 0 { lock.lock(); demand += more; lock.unlock() }
    }

    func cancel() {
        lock.lock()
        downstream = nil
        let ups = upstreams; upstreams = [nil, nil]
        lock.unlock()
        ups.forEach { $0?.cancel() }
    }
}

private struct LBCombineLatestSide<Input, X, Y, Failure: Error, Downstream: Subscriber>: Subscriber
    where Downstream.Input == (X, Y), Downstream.Failure == Failure {
    let combineIdentifier = CombineIdentifier()
    let inner: LBCombineLatestInner<X, Y, Failure, Downstream>
    let index: Int
    let wrap: (Input) -> LBEither<X, Y>
    init(_ inner: LBCombineLatestInner<X, Y, Failure, Downstream>, index: Int, wrap: @escaping (Input) -> LBEither<X, Y>) {
        self.inner = inner; self.index = index; self.wrap = wrap
    }
    func receive(subscription: Subscription) { inner.attach(subscription, index: index) }
    func receive(_ input: Input) -> Subscribers.Demand { inner.receive(wrap(input)); return .none }
    func receive(completion: Subscribers.Completion<Failure>) { inner.receive(completion: completion) }
}
