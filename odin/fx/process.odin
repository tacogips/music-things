package fx

import "core:math"
import "../dsp"

@(private)
finite :: proc(x: f32) -> bool { return !math.is_nan(x) && !math.is_inf(x, 0) }

Context :: struct { sample_rate: f32 }

reset :: proc(effect: ^Effect) -> bool {
 if effect == nil || !effect.initialized { return false }
 _, ok := describe(effect.kind)
 if !ok { return false }
 effect.poles = {}
 effect.filters = {}
 return true
}

@(private)
overlap :: proc(a: rawptr, an: uintptr, b: rawptr, bn: uintptr) -> bool {
 if an == 0 || bn == 0 { return false }
 x, y := uintptr(a), uintptr(b)
 return (y-x < an) if x <= y else (x-y < bn)
}

process :: proc(effect: ^Effect, ctx: Context, left, right: []f32) -> bool {
 if effect == nil || !effect.initialized { return false }
 d, ok := describe(effect.kind)
 if !ok || !finite(ctx.sample_rate) || ctx.sample_rate <= 0 || 0.49*ctx.sample_rate < 10 { return false }
 for i in 0..<d.count {
  v := effect.values[i]
  if !finite(v) || v < d.params[i].minimum || v > d.params[i].maximum { return false }
 }
 ln, rn := uintptr(len(left))*size_of(f32), uintptr(len(right))*size_of(f32)
 if overlap(raw_data(left), ln, raw_data(right), rn) || overlap(raw_data(left), ln, effect, size_of(Effect)) || overlap(raw_data(right), rn, effect, size_of(Effect)) { return false }
 n := min(len(left), len(right))
 for i in 0..<n { if !finite(left[i]) || !finite(right[i]) { return false } }
 switch effect.kind {
 case .Gain, .Dry_Wet:
  index := 0 if effect.kind == .Gain else 1
  gain := dsp.db_to_gain(effect.values[index])
  for i in 0..<n { left[i] *= gain; right[i] *= gain }
 case .Mute:
  if effect.values[0] >= 0.5 { for i in 0..<n { left[i] = 0; right[i] = 0 } }
 case .Polarity:
  for i in 0..<n {
   if effect.values[0] >= 0.5 { left[i] = -left[i] }
   if effect.values[1] >= 0.5 { right[i] = -right[i] }
  }
 case .Dc_Offset:
  a := dsp.one_pole_coef(effect.values[0], ctx.sample_rate)
  for i in 0..<n { left[i] = dsp.one_pole_hp(&effect.poles[0], left[i], a); right[i] = dsp.one_pole_hp(&effect.poles[1], right[i], a) }
 case .Section:
 case .Channel_Divider:
  mode := 0
  if effect.values[0] >= 0.5 { mode = 1 }
  if effect.values[0] >= 1.5 { mode = 2 }
  if effect.values[0] >= 2.5 { mode = 3 }
  for i in 0..<n {
   switch mode {
   case 1: right[i] = left[i]
   case 2: left[i] = right[i]
   case 3: left[i], right[i] = right[i], left[i]
   }
  }
 case .Fir_Crossover:
  shape := dsp.Biquad_Shape.Lowpass
  if effect.values[1] >= 0.5 { shape = .Highpass }
  for &filter in effect.filters { dsp.biquad_set(&filter, shape, effect.values[0], 0.707, 0, ctx.sample_rate) }
  for i in 0..<n {
   left[i] = dsp.biquad_run(&effect.filters[2], dsp.biquad_run(&effect.filters[0], left[i]))
   right[i] = dsp.biquad_run(&effect.filters[3], dsp.biquad_run(&effect.filters[1], right[i]))
  }
 }
 return true
}
