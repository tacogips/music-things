package fx

import "core:testing"
import "core:math"

@(test)
parameter_writes :: proc(t: ^testing.T) {
 e: Effect
 testing.expect(t, init(&e, .Gain))
 testing.expect(t, set_named(&e, "gain", 100))
 testing.expect(t, e.values[0] == 24)
 before := e
 testing.expect(t, !set_named(&e, "Gain", 1))
 testing.expect(t, !set(&e, 1, 1))
 testing.expect(t, e == before)
 testing.expect(t, set(&e, 0, math.nan_f32()))
 testing.expect(t, e.values[0] == 0)
}

@(test)
parameter_bounds_and_preservation :: proc(t: ^testing.T) {
 for kind in Kind {
  e: Effect
  testing.expect(t, init(&e, kind))
  d, ok := describe(kind)
  testing.expect(t, ok)
  for i in 0..<d.count {
   before := e
   testing.expect(t, set(&e, i, -1e30))
   testing.expect(t, e.values[i] == d.params[i].minimum)
   for j in 0..<len(e.values) {
    if j != i { testing.expect(t, e.values[j] == before.values[j]) }
   }
   testing.expect(t, set_named(&e, d.params[i].name, 1e30))
   testing.expect(t, e.values[i] == d.params[i].maximum)
  }
  before := e
  testing.expect(t, !set(&e, -1, 0))
  testing.expect(t, !set(&e, d.count, 0))
  testing.expect(t, !set_named(&e, "unknown", 0))
  testing.expect(t, e == before)
 }
}

@(test)
public_lookup_and_read :: proc(t: ^testing.T) {
 for i in 0..<8 {
  kind := Kind(i)
  d, _ := describe(kind)
  found, ok := kind_by_name(d.name)
  testing.expect(t, ok && found == kind)
  effect: Effect
  testing.expect(t, init(&effect, kind))
  for index in 0..<d.count {
   value, valid := get(&effect, index)
   testing.expect(t, valid && value == d.params[index].default_value)
  }
  _, valid := get(&effect, d.count)
  testing.expect(t, !valid)
 }
 _, ok := kind_by_name("Gain")
 testing.expect(t, !ok)
 _, valid := get(nil, 0)
 testing.expect(t, !valid)
}
