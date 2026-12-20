package dsp

import "core:testing"

@(test)
biquad_blocks_and_reset :: proc(t: ^testing.T) {
 for shape in Biquad_Shape {
  scalar := biquad_identity()
  biquad_set(&scalar, shape, 1000, 0.707, 6, 48000)
  blocked := scalar
  input := [7]f32{1, 0, -0.5, 0.25, 0, 1, -1}
  expected := input
  for &x in expected { x = biquad_run(&scalar, x) }
  biquad_run_buffer(&blocked, input[:0])
  biquad_run_buffer(&blocked, input[:1])
  biquad_run_buffer(&blocked, input[1:4])
  biquad_run_buffer(&blocked, input[4:])
  for x, i in input { testing.expect_value(t, x, expected[i]) }
  testing.expect_value(t, blocked.z1, scalar.z1)
  testing.expect_value(t, blocked.z2, scalar.z2)
  biquad_reset(&blocked)
  testing.expect_value(t, blocked.z1, f32(0))
  testing.expect_value(t, blocked.z2, f32(0))
  biquad_set(&blocked, shape, 1000, 1, 0, 0)
  testing.expect_value(t, biquad_run(&blocked, 0.5), f32(0.5))
 }
}

@(test)
biquad_update_preserves_state :: proc(t: ^testing.T) {
 b := biquad_identity()
 biquad_set(&b, .Lowpass, 1000, 0.7, 0, 48000)
 _ = biquad_run(&b, 1)
 z1, z2 := b.z1, b.z2
 testing.expect(t, z1 != 0 || z2 != 0)
 biquad_set(&b, .Highpass, 2000, 0.8, 0, 48000)
 testing.expect_value(t, b.z1, z1)
 testing.expect_value(t, b.z2, z2)
}
