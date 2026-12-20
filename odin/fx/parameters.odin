package fx

import "core:math"
import "../dsp"

// Effect owns its parameter cells. Initialization does not allocate.
Effect :: struct {
 kind: Kind,
 initialized: bool,
 values: [28]f32,
 poles: [2]dsp.One_Pole,
 filters: [4]dsp.Biquad,
}

init :: proc(effect: ^Effect, kind: Kind) -> bool {
 if effect == nil { return false }
 d, ok := describe(kind)
 if !ok { return false }
 next := Effect{kind = kind, initialized = true}
 for i in 0..<d.count { next.values[i] = d.params[i].default_value }
 effect^ = next
 return true
}

set :: proc(effect: ^Effect, index: int, value: f32) -> bool {
 if effect == nil || !effect.initialized { return false }
 d, ok := describe(effect.kind)
 if !ok || index < 0 || index >= d.count { return false }
 p := d.params[index]
 v := value
 if math.is_nan(v) { v = p.default_value }
 if v < p.minimum { v = p.minimum }
 if v > p.maximum { v = p.maximum }
 effect.values[index] = v
 return true
}

set_named :: proc(effect: ^Effect, name: string, value: f32) -> bool {
 if effect == nil || !effect.initialized { return false }
 d, ok := describe(effect.kind)
 if !ok { return false }
 for i in 0..<d.count {
  if d.params[i].name == name { return set(effect, i, value) }
 }
 return false
}

// get reads only active cells from an initialized effect.
get :: proc(effect: ^Effect, index: int) -> (f32, bool) {
 if effect == nil || !effect.initialized { return 0, false }
 d, ok := describe(effect.kind)
 if !ok || index < 0 || index >= d.count { return 0, false }
 return effect.values[index], true
}

// kind_by_name resolves canonical, case-sensitive catalog names.
kind_by_name :: proc(name: string) -> (Kind, bool) {
 for i in 0..<8 {
  kind := Kind(i)
  d, ok := describe(kind)
  if ok && d.name == name { return kind, true }
 }
 return {}, false
}
