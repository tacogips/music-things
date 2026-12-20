package consumer

import "core:math"
import "core:testing"
import eq ".."

@(test)
boundaries_and_denials :: proc(t: ^testing.T) {
 for k in 0..<10 {
  kind := eq.Kind(k)
  d, _ := eq.describe(kind)
  for warm in ([2]bool{false, true}) {
   p: eq.Processor
   if warm {
    testing.expect(t, eq.prepare(&p, kind, 48000))
    testing.expect(t, eq.set(&p, 0, d.params[0].minimum))
    l := [2]f32{1, 0}; r := [2]f32{0, 0}
    testing.expect(t, eq.process(&p, l[:], r[:]))
    testing.expect(t, eq.set_bypass(&p, true))
   }
   twin := p
   for rate in ([4]f32{transmute(f32)(u32(0x45f9ffff)), transmute(f32)(u32(0x47bb8001)), 768000, transmute(f32)(u32(0x7fc00000))}) {
    testing.expect(t, !eq.prepare(&p, kind, rate))
    testing.expect(t, p == twin)
   }
   testing.expect(t, !eq.prepare(&p, eq.Kind(100), 48000) && p == twin)
   if warm {
    testing.expect(t, !eq.set(&p, -1, 0) && !eq.set(&p, d.count, 0))
    testing.expect(t, !eq.set_named(&p, "missing", 0))
    for def, i in d.params[:d.count] {
     testing.expect(t, !eq.set(&p, i, transmute(f32)(u32(0x7fc00000))))
     testing.expect(t, !eq.set(&p, i, math.nextafter(def.minimum, f32(-1e30))))
     testing.expect(t, !eq.set(&p, i, math.nextafter(def.maximum, f32(1e30))))
    }
    testing.expect(t, p == twin)
    testing.expect(t, eq.set_bypass(&p, false) && eq.set_bypass(&twin, false))
    a := [2]f32{0, 0}; b := a; c := a; e := a
    testing.expect(t, eq.process(&p, a[:], b[:]) && eq.process(&twin, c[:], e[:]))
    testing.expect(t, a == c && b == e)
   }
  }
  for rate in ([2]f32{8000, 96000}) { p: eq.Processor; testing.expect(t, eq.prepare(&p, kind, rate)) }
  p: eq.Processor
  testing.expect(t, eq.prepare(&p, kind, 48000))
  for def, i in d.params[:d.count] { testing.expect(t, eq.set(&p, i, def.minimum) && eq.set(&p, i, def.maximum)) }
 }
}

@(test)
render_contract :: proc(t: ^testing.T) {
 for k in 0..<10 {
  p: eq.Processor
  testing.expect(t, eq.prepare(&p, eq.Kind(k), 48000))
  for direction in 0..<2 {
   testing.expect(t, eq.reset(&p))
   l := [5]f32{1, 0, 0, 0, 99}; r := [4]f32{}
   if direction == 1 { l = {}; r[0] = 1 }
   testing.expect(t, eq.process(&p, l[:], r[:]))
   if direction == 0 { testing.expect(t, r == [4]f32{} && l[4] == 99) } else { testing.expect(t, l == [5]f32{}) }
  }
  before := p
  overlap := [5]f32{1,2,3,4,5}; saved := overlap
  testing.expect(t, !eq.process(&p, overlap[:4], overlap[1:]) && overlap == saved && p == before)
  l := [4]f32{1,2,3,4}; r := [4]f32{0,0,0,transmute(f32)(u32(0x7fc00000))}
  testing.expect(t, !eq.process(&p, l[:], r[:]) && l == [4]f32{1,2,3,4} && p == before)
  testing.expect(t, eq.process(&p, l[:0], r[:0]) && p == before)
  testing.expect(t, eq.set_bypass(&p, true))
  before = p; l = {1,2,3,4}; r = {4,3,2,1}
  saved_l, saved_r := transmute([4]u32)l, transmute([4]u32)r
  testing.expect(t, eq.process(&p, l[:], r[:]) && p == before && transmute([4]u32)l == saved_l && transmute([4]u32)r == saved_r)
  testing.expect(t, eq.set_bypass(&p, false) && eq.reset(&p))
  fresh: eq.Processor; testing.expect(t, eq.prepare(&fresh, eq.Kind(k), 48000))
  testing.expect(t, p == fresh)
  testing.expect(t, eq.prepare(&p, eq.Kind(k), 96000) && eq.prepare(&fresh, eq.Kind(k), 96000) && p == fresh)
  for bypass in ([2]bool{false,true}) {
   testing.expect(t, eq.set_bypass(&p, bypass))
   old, old_temp := context.allocator, context.temp_allocator
   trap := old; trap.procedure = nil
   context.allocator, context.temp_allocator = trap, trap
   ok1 := eq.process(&p, l[:], r[:]); ok2 := eq.process(&p, l[:], r[:])
   context.allocator, context.temp_allocator = old, old_temp
   testing.expect(t, ok1 && ok2)
  }
 }
}

@(test)
low_cutoff_stability :: proc(t: ^testing.T) {
 p: eq.Processor
 testing.expect(t, eq.prepare(&p, .Lpf, 96000) && eq.set(&p, 0, 20))
 l, r: [256]f32
 for block in 0..<16_384/256 {
  for i in 0..<256 { l[i] = 0.5; r[i] = -0.25 }
  testing.expect(t, eq.process(&p, l[:], r[:]))
  if block == 16_384/256-1 {
   for i in 0..<256 { testing.expect(t, !math.is_nan(l[i]) && !math.is_inf(l[i]) && !math.is_nan(r[i]) && !math.is_inf(r[i]) && l[i]/0.5 >= 0.8 && l[i]/0.5 <= 1.2 && r[i]/-0.25 >= 0.8 && r[i]/-0.25 <= 1.2) }
  }
 }
}

@(test)
reset_preserves_changed_controls :: proc(t: ^testing.T) {
 for k in 0..<10 {
  kind := eq.Kind(k)
  d, ok := eq.describe(kind)
  testing.expect(t, ok)
  p, fresh: eq.Processor
  testing.expect(t, eq.prepare(&p, kind, 48000) && eq.prepare(&fresh, kind, 48000))
  for def, i in d.params[:d.count] {
   value := def.minimum + (def.maximum - def.minimum) * 0.25
   testing.expect(t, eq.set(&p, i, value) && eq.set(&fresh, i, value))
  }
  l := [4]f32{1, 0, 0, 0}; r := [4]f32{0, 1, 0, 0}
  testing.expect(t, eq.process(&p, l[:], r[:]) && eq.reset(&p))
  testing.expect(t, p == fresh)
 }
}
