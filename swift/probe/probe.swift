// -parse-stdlib probe: no standard library, only Builtin.
@_silgen_name("lb_probe_add")
public func add(_ a: Builtin.Int64, _ b: Builtin.Int64) -> Builtin.Int64 {
  return Builtin.add_Int64(a, b)
}
