// LogicBridge: SwiftUI.LazyState (macOS 14+, the storage the @State macro of the 26 SDKs generates). Layout as in
// Apple's SDK interface: @frozen, stored properties _storage and _location in this order, Storage with the cases
// thunk and value - clients built with that SDK construct and read these fields directly (inlined code).
// The initial value is computed once, when the property is first installed in a view (that is the point of the type),
// and kept in the view's state slot like State's.
import Swift

@frozen
@propertyWrapper
public struct LazyState<Value>: DynamicProperty {
    public enum Storage: @unchecked Sendable {
        case thunk(() -> Value)
        case value(Value)
    }
    @usableFromInline internal var _storage: Storage
    @usableFromInline internal var _location: AnyLocation<Value>?

    public init(wrappedValue thunk: @autoclosure @escaping () -> Value) {
        _storage = .thunk(thunk)
        _location = nil
    }
    public init(initialValue thunk: @escaping () -> Value) {
        _storage = .thunk(thunk)
        _location = nil
    }

    internal var _initialValue: Value {
        switch _storage {
        case .value(let value): return value
        case .thunk(let make): return make()
        }
    }
    public var wrappedValue: Value {
        get { _location?.get() ?? _initialValue }
        nonmutating set {
            guard let location = _location else {
                _unsupported("write to a @State (LazyState) that is not installed in a view (ignored)")
                return
            }
            location.set(newValue)
        }
    }
    public var projectedValue: Binding<Value> {
        guard let location = _location else { return .constant(_initialValue) }
        return Binding(location: location)
    }
}

extension LazyState: _InstallableProperty {
    static func _install(at pointer: UnsafeMutableRawPointer, _ ctx: _Context) {
        let state = pointer.assumingMemoryBound(to: LazyState<Value>.self)
        let storage = state.pointee._storage
        let location: _StoredLocation<Value> = ctx.host.slot(ctx.path) {
            let initial: Value
            switch storage {
            case .value(let value): initial = value
            case .thunk(let make): initial = make()
            }
            return _StoredLocation<Value>(initial, host: ctx.host, path: ctx.path)
        }
        state.pointee._location = location
    }
}
