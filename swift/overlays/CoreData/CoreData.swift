// LogicBridge: Swift CoreData overlay, reduced to the API Logic Pro 12 imports from CoreData.framework.
// Signatures follow Apple's SDK; implementations call cocotron's Objective-C CoreData.
@_exported import CoreData // Clang module
import Foundation
import Combine
import ObjectiveC

extension NSManagedObjectContext {
    // The Objective-C methods are called through their IMPs: Swift's overload resolution would otherwise pick these
    // generic overlay methods again (unbounded recursion).
    // NSError ** is a +0 Objective-C out parameter. Swift must retain the
    // result on writeback before the context drains its autorelease pool.
    private typealias LBFetchIMP = @convention(c) (AnyObject, Selector, AnyObject, AutoreleasingUnsafeMutablePointer<NSError?>?) -> NSArray?
    private typealias LBCountIMP = @convention(c) (AnyObject, Selector, AnyObject, AutoreleasingUnsafeMutablePointer<NSError?>?) -> UInt
    private typealias LBBlockIMP = @convention(c) (AnyObject, Selector, @convention(block) () -> Void) -> Void

    private func lbIMP<T>(_ name: String, as type: T.Type) -> (Selector, T) {
        let sel = NSSelectorFromString(name)
        return (sel, unsafeBitCast(class_getMethodImplementation(object_getClass(self), sel), to: type))
    }

    public func fetch<T>(_ request: NSFetchRequest<T>) throws -> [T] where T: NSFetchRequestResult {
        let (sel, imp) = lbIMP("executeFetchRequest:error:", as: LBFetchIMP.self)
        var error: NSError?
        guard let result = imp(self, sel, request, &error) else { throw error ?? NSError(domain: NSCocoaErrorDomain, code: 134060) }
        return result as! [T]
    }

    public func count<T>(for request: NSFetchRequest<T>) throws -> Int where T: NSFetchRequestResult {
        let (sel, imp) = lbIMP("countForFetchRequest:error:", as: LBCountIMP.self)
        var error: NSError?
        let n = imp(self, sel, request, &error)
        if n == UInt(bitPattern: NSNotFound) { throw error ?? NSError(domain: NSCocoaErrorDomain, code: 134060) }
        return Int(n)
    }

    public func performAndWait<T>(_ block: () throws -> T) rethrows -> T {
        let (sel, imp) = lbIMP("performBlockAndWait:", as: LBBlockIMP.self)
        return try withoutActuallyEscaping(block) { escapable in
            var result: Result<T, Error>!
            imp(self, sel, { result = Result { try escapable() } })
            switch result! {
            case .success(let value): return value
            case .failure(let error): try { throw error }(); fatalError("unreachable")
            }
        }
    }
}

private var lbObjectWillChangeKey: UInt8 = 0
extension NSManagedObject: ObservableObject {
    /// One publisher per managed object (kept as an associated object, as Apple's lives with the object).
    public var objectWillChange: ObservableObjectPublisher {
        if let p = objc_getAssociatedObject(self, &lbObjectWillChangeKey) as? ObservableObjectPublisher { return p }
        let p = ObservableObjectPublisher()
        objc_setAssociatedObject(self, &lbObjectWillChangeKey, p, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return p
    }
}

// MARK: Logic Pro 13 (macOS 12 async API)
extension NSManagedObjectContext {
    public enum ScheduledTaskType {
        /// Runs the block right away when called on the context's own (main) queue, else as soon as the queue allows.
        case immediate
        /// Always appends the block to the end of the context's queue.
        case enqueued
    }

    public func perform<T>(schedule: NSManagedObjectContext.ScheduledTaskType = .immediate,
                           _ block: @escaping () throws -> T) async rethrows -> T {
        let result: Result<T, Error> = await withCheckedContinuation { continuation in
            let run: () -> Void = { continuation.resume(returning: Result { try block() }) }
            if schedule == .immediate && self.concurrencyType == .mainQueueConcurrencyType && Thread.isMainThread {
                // synchronous: the non-escaping block IMP is right here
                let (sel, imp) = lbIMP("performBlockAndWait:", as: LBBlockIMP.self)
                imp(self, sel, run)
            } else {
                // performBlock: keeps the block, so it must go in as an escaping block (the imported ObjC method;
                // the async overload above cannot be chosen from this synchronous closure)
                self.perform(run)
            }
        }
        switch result {
        case .success(let value): return value
        case .failure(let error): try { throw error }(); fatalError("unreachable")
        }
    }
}

extension NSPersistentContainer {
    public func performBackgroundTask<T>(_ block: @escaping (NSManagedObjectContext) throws -> T) async rethrows -> T {
        let context = newBackgroundContext()!  // never nil (Cocotron header lacks the nullability annotation)
        return try await context.perform(schedule: .enqueued) { try block(context) }
    }
}

extension CocoaError.Code {
    /// NSValidationMissingMandatoryPropertyError (Core Data, 1570).
    public static var validationMissingMandatoryProperty: CocoaError.Code { return CocoaError.Code(rawValue: 1570) }
}
