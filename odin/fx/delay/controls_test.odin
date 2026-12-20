package delay

import "core:testing"

@(test)
controls_validation_and_reset :: proc(t: ^testing.T) {
 storage: [324]f32
 p: Processor
 testing.expect(t, prepare(&p, .Time_Align, 8000, storage[:]))
 testing.expect(t, set_signed_ms(&p, -12))
 testing.expect(t, p.values[0] == 12 && p.values[1] == 0 && p.taps[0] == 96)
 testing.expect(t, set_signed_ms(&p, 7))
 testing.expect(t, p.values[0] == 0 && p.values[1] == 7 && p.taps[1] == 56)
 testing.expect(t, !set_named(&p, "missing", 3) && !set_signed_ms(&p, 21))
 testing.expect(t, p.values[0] == 0 && p.values[1] == 7)
 p.workspace[0] = 1
 p.lines[0].position = 1
 p.poles[0].z = 1
 testing.expect(t, set_bypass(&p, true) && reset(&p))
 testing.expect(t, p.workspace[0] == 0 && p.lines[0].position == 0 && p.poles[0].z == 0)
 testing.expect(t, p.bypass && p.values[1] == 7 && p.taps[1] == 56)
}

@(test)
impulse_and_split_continuity :: proc(t: ^testing.T) {
 a_storage, b_storage: [32000]f32
 a, b: Processor
 testing.expect(t, prepare(&a, .Delay, 8000, a_storage[:]))
 testing.expect(t, prepare(&b, .Delay, 8000, b_storage[:]))
 processors := [2]^Processor{&a, &b}
 for p in processors {
  testing.expect(t, set(p, 0, 0))
  testing.expect(t, set(p, 1, 0))
  testing.expect(t, set(p, 3, 1))
 }
 l1 := [4]f32{1, 0, 0, 0}; r1: [4]f32
 l2 := l1; r2 := r1
 testing.expect(t, process(&a, l1[:], r1[:]))
 testing.expect(t, process(&b, l2[:1], r2[:1]))
 testing.expect(t, process(&b, l2[1:], r2[1:]))
 testing.expect(t, l1[0] == 0 && l1[1] == 1 && l1 == l2 && r1 == r2)
}
