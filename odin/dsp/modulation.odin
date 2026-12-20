package dsp

import "core:math"

// State is owned by the caller and may be copied for save/restore.
One_Pole :: struct { z: f32 }
Follower :: struct { env: f32 }
LFO :: struct { phase: f32 }
RNG :: struct { s: u32 }

clampf :: proc(x, lo, hi: f32) -> f32 {
 if !finite(lo) || !finite(hi) || lo > hi { return 0 }
 if math.is_nan(x) { return lo }
 return clamp(x, lo, hi)
}
one_pole_coef :: proc(freq, sr: f32) -> f32 {
 if !finite(sr) || sr <= 0 || 0.49*sr < 0.01 { return 0 }
 return 1 - math.exp(-2*math.PI*clampf(freq, 0.01, 0.49*sr)/sr)
}
one_pole_time_coef :: proc(seconds, sr: f32) -> f32 {
 if !finite(sr) || sr <= 0 { return 0 }
 s := seconds if finite(seconds) else 0
 return 1 - math.exp(-1/(max(s, 1e-5)*sr))
}
one_pole_lp :: proc(p: ^One_Pole, x, a: f32) -> f32 {
 if p == nil { return 0 }
 sample := x if finite(x) else 0
 p.z += clampf(a, 0, 1)*(sample-p.z)
 if !finite(p.z) { p.z = 0 }
 return p.z
}
one_pole_hp :: proc(p: ^One_Pole, x, a: f32) -> f32 {
 if p == nil { return 0 }
 sample := x if finite(x) else 0
 next := p.z + clampf(a, 0, 1)*(sample-p.z)
 if !finite(next) { p.z = 0; return 0 }
 p.z = next
 y := sample-next
 if !finite(y) { p.z = 0; return 0 }
 return y
}
follower_run :: proc(f: ^Follower, x, attack, release: f32) -> f32 {
 if f == nil { return 0 }
 sample := x if finite(x) else 0
 target := abs(sample)
 c := attack if target > f.env else release
 f.env += clampf(c, 0, 1)*(target-f.env)
 if !finite(f.env) { f.env = 0 }
 return f.env
}
lfo_reset :: proc(l: ^LFO, phase: f32) {
 if l == nil { return }
 l.phase = phase-math.floor(phase) if finite(phase) else 0
}
lfo_next :: proc(l: ^LFO, rate, sr: f32) -> f32 {
 if l == nil { return 0 }
 if !finite(l.phase) { l.phase = 0 }
 y := math.sin(2*math.PI*l.phase)
 if finite(rate) && rate >= 0 && finite(sr) && sr > 0 {
  increment := rate/sr
  if finite(increment) {
   phase := l.phase+increment
   if finite(phase) { l.phase = phase-math.floor(phase) }
  }
 }
 return y
}
lfo_uni :: proc(l: ^LFO, rate, sr: f32) -> f32 { return 0.5+0.5*lfo_next(l, rate, sr) }
rng_seed :: proc(seed: u32) -> RNG { return {seed if seed != 0 else 0x9e3779b9} }
rng_next :: proc(r: ^RNG) -> u32 {
 if r == nil { return 0 }
 x := r.s if r.s != 0 else u32(0x9e3779b9)
 x ~= x << 13
 x ~= x >> 17
 x ~= x << 5
 r.s = x
 return x
}
rng_unit :: proc(r: ^RNG) -> f32 { return f32(rng_next(r) >> 8)/16777216 }
rng_bipolar :: proc(r: ^RNG) -> f32 { return rng_unit(r)*2-1 }

shaper_tanh :: proc(x: f32) -> f32 {
 if !finite(x) {
  if x > 0 { return 1 }
  if x < 0 { return -1 }
  return 0
 }
 v := clamp(x, -4.5, 4.5)
 v2 := v*v
 return clamp(v*(27+v2)/(27+9*v2), -1, 1)
}
soft_clip :: proc(x: f32) -> f32 {
 v := clampf(x, -1, 1)
 return v-v*v*v/3
}
db_to_gain :: proc(db: f32) -> f32 { return math.pow(f32(10), clampf(db, -120, 48)/20) }
gain_to_db :: proc(g: f32) -> f32 {
 v := abs(g) if finite(g) else 0
 return 20*math.log10(max(v, 1e-6))
}
pan_gains :: proc(pan: f32) -> (f32, f32) {
 p := clampf(pan, 0, 1)
 if p >= 1 { return 0, 1 }
 return math.cos(p*math.PI/2), math.sin(p*math.PI/2)
}
balance_gains :: proc(pan: f32) -> (f32, f32) {
 p := clampf(pan, 0, 1)
 return min(2*(1-p), 1), min(2*p, 1)
}
