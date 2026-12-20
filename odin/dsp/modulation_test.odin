package dsp

import "core:testing"
import "core:math"

@(test)
modulation_state_test :: proc(t: ^testing.T) {
 r := rng_seed(1)
 testing.expect_value(t, rng_next(&r), u32(270369))
 saved := r
 x := rng_unit(&r)
 testing.expect_value(t, x, rng_unit(&saved))
 f := Follower{}
 testing.expect_value(t, follower_run(&f, -2, 0.5, 0.25), f32(1))
 testing.expect_value(t, follower_run(&f, 0, 0.5, 0.25), f32(0.75))
 l := LFO{}
 testing.expect_value(t, lfo_next(&l, 1, 4), f32(0))
 testing.expect_value(t, l.phase, f32(0.25))
}

@(test)
modulation_continuation_test :: proc(t: ^testing.T) {
 // An uneven split must preserve every state transition, including an empty block.
 input := [7]f32{1, -0.5, 0, 0.25, -1, 0.75, 0}
 whole, split: One_Pole
 expected, actual: [7]f32
 for x, i in input { expected[i] = one_pole_lp(&whole, x, 0.25) }
 for x, i in input[:3] { actual[i] = one_pole_lp(&split, x, 0.25) }
 for x in input[3:3] { _ = one_pole_lp(&split, x, 0.25) }
 for x, i in input[3:] { actual[i+3] = one_pole_lp(&split, x, 0.25) }
 for x, i in expected { testing.expect_value(t, actual[i], x) }
 testing.expect_value(t, split.z, whole.z)

 l := LFO{}
 lfo_reset(&l, -0.25)
 testing.expect_value(t, l.phase, f32(0.75))
 _ = lfo_next(&l, 1, 4)
 testing.expect_value(t, l.phase, f32(0))
 before := l.phase
 _ = lfo_next(&l, 1, 0)
 testing.expect_value(t, l.phase, before)

 a := rng_seed(0)
 b := rng_seed(0x9e3779b9)
 for _ in 0..<16 { testing.expect_value(t, rng_next(&a), rng_next(&b)) }
}

@(test)
follower_continuation_and_bounds_test :: proc(t: ^testing.T) {
 input := [8]f32{0, -1, 0.25, 2, 0, -0.5, 1, 0}
 whole, split: Follower
 expected, actual: [8]f32
 for x, i in input {
  previous := whole.env
  expected[i] = follower_run(&whole, x, 0.5, 0.25)
  testing.expect(t, expected[i] >= min(previous, abs(x)))
  testing.expect(t, expected[i] <= max(previous, abs(x)))
 }
 for x, i in input[:3] { actual[i] = follower_run(&split, x, 0.5, 0.25) }
 saved := split
 for x, i in input[3:] { actual[i+3] = follower_run(&split, x, 0.5, 0.25) }
 for x, i in expected { testing.expect_value(t, actual[i], x) }
 for x, i in input[3:] { testing.expect_value(t, follower_run(&saved, x, 0.5, 0.25), expected[i+3]) }
 testing.expect_value(t, split.env, whole.env)
}

@(test)
modulation_nonfinite_recovery_test :: proc(t: ^testing.T) {
 p: One_Pole
 largest: f32 = 3.4028234663852886e38
 _ = one_pole_hp(&p, largest, 1)
 testing.expect_value(t, one_pole_hp(&p, -largest, 1), f32(0))
 testing.expect_value(t, p.z, f32(0))
 testing.expect_value(t, one_pole_hp(&p, 2, 0.5), f32(1))
 for bad in ([?]f32{math.nan_f32(), math.inf_f32(1), math.inf_f32(-1)}) {
  p = {}
  testing.expect_value(t, one_pole_lp(&p, bad, 1), f32(0))
  testing.expect_value(t, one_pole_hp(&p, bad, 1), f32(0))
  f: Follower
  testing.expect_value(t, follower_run(&f, bad, 1, 1), f32(0))
  l: LFO
  lfo_reset(&l, bad)
  testing.expect_value(t, l.phase, f32(0))
  testing.expect(t, finite(shaper_tanh(bad)))
  testing.expect(t, finite(soft_clip(bad)))
  testing.expect(t, finite(db_to_gain(bad)))
 }
}
