package eq

import "core:math"
import dsp "../../dsp"

Processor :: struct {
 ready: bool,
 kind: Kind,
 rate: f32,
 bypass: bool,
 values: [10]f32,
 filters: [16]dsp.Biquad,
}

finite :: proc(x: f32) -> bool { return !math.is_nan(x) && !math.is_inf(x) }

slot :: proc(stage, channel: int) -> int { return 2*stage + channel }

stage :: proc(p: ^Processor, index: int, shape: dsp.Biquad_Shape, freq, q, gain: f32) {
 for channel in 0..<2 { dsp.biquad_set(&p.filters[slot(index, channel)], shape, freq, q, gain, p.rate) }
}

configure :: proc(p: ^Processor) {
 v := p.values
 switch p.kind {
 case .Lpf: stage(p, 0, .Lowpass, v[0], v[1], 0)
 case .Hpf: stage(p, 0, .Highpass, v[0], v[1], 0)
 case .Bpf: stage(p, 0, .Bandpass, v[0], v[1], 0)
 case .Notch: stage(p, 0, .Notch, v[0], v[1], 0)
 case .Narrow: stage(p, 0, .Bandpass, v[0], clamp(1/v[1], 0.1, 20), 0)
 case .Peq:
  stage(p, 0, .Low_Shelf, v[0], 0.707, v[1])
  stage(p, 1, .Peak, v[2], v[4], v[3])
  stage(p, 2, .Peak, v[5], v[7], v[6])
  stage(p, 3, .High_Shelf, v[8], 0.707, v[9])
 case .Geq:
  frequencies := [8]f32{63, 125, 250, 500, 1000, 2000, 4000, 8000}
  for freq, i in frequencies { stage(p, i, .Peak, freq, 1.4, v[i]) }
 case .Tilt:
  stage(p, 0, .Low_Shelf, v[0], 0.707, -v[1]*0.5)
  stage(p, 1, .High_Shelf, v[0], 0.707, v[1]*0.5)
 case .Tone:
  stage(p, 0, .Low_Shelf, 150, 0.707, v[0])
  stage(p, 1, .High_Shelf, 3000, 0.707, v[1])
 case .Loudness_Eq:
  boost := clamp(-v[0], 0, 24)
  stage(p, 0, .Low_Shelf, 80, 0.707, boost)
  stage(p, 1, .High_Shelf, 8000, 0.707, boost*0.5)
 }
}

prepare :: proc(p: ^Processor, kind: Kind, rate: f32) -> bool {
 d, ok := describe(kind)
 if p == nil || !ok || !finite(rate) || rate < 8000 || rate > 96000 { return false }
 candidate := Processor{ready = true, kind = kind, rate = rate}
 for i in 0..<d.count { candidate.values[i] = d.params[i].default_value }
 configure(&candidate)
 p^ = candidate
 return true
}

get :: proc(p: ^Processor, index: int) -> (f32, bool) {
 if p == nil || !p.ready { return 0, false }
 d, ok := describe(p.kind)
 if !ok || index < 0 || index >= d.count { return 0, false }
 return p.values[index], true
}

set :: proc(p: ^Processor, index: int, value: f32) -> bool {
 if p == nil || !p.ready { return false }
 d, ok := describe(p.kind)
 if !ok || index < 0 || index >= d.count || !finite(value) { return false }
 def := d.params[index]
 if value < def.minimum || value > def.maximum { return false }
 p.values[index] = value
 configure(p)
 return true
}

set_named :: proc(p: ^Processor, name: string, value: f32) -> bool {
 if p == nil || !p.ready { return false }
 d, ok := describe(p.kind)
 if !ok { return false }
 for i in 0..<d.count { if d.params[i].name == name { return set(p, i, value) } }
 return false
}

set_bypass :: proc(p: ^Processor, bypass: bool) -> bool {
 if p == nil || !p.ready { return false }
 p.bypass = bypass
 return true
}

reset :: proc(p: ^Processor) -> bool {
 if p == nil || !p.ready { return false }
 for &filter in p.filters { dsp.biquad_reset(&filter) }
 return true
}

@(private)
overlap :: proc(a: rawptr, an: uintptr, b: rawptr, bn: uintptr) -> bool {
 if an == 0 || bn == 0 { return false }
 x, y := uintptr(a), uintptr(b)
 return (y-x < an) if x <= y else (x-y < bn)
}

process :: proc(p: ^Processor, left, right: []f32) -> bool {
 if p == nil || !p.ready { return false }
 d, ok := describe(p.kind)
 if !ok || !finite(p.rate) || p.rate < 8000 || p.rate > 96000 { return false }
 for i in 0..<d.count {
  v := p.values[i]
  if !finite(v) || v < d.params[i].minimum || v > d.params[i].maximum { return false }
 }
 ln, rn := uintptr(len(left))*size_of(f32), uintptr(len(right))*size_of(f32)
 if overlap(raw_data(left), ln, raw_data(right), rn) || overlap(raw_data(left), ln, p, size_of(Processor)) || overlap(raw_data(right), rn, p, size_of(Processor)) { return false }
 n := min(len(left), len(right))
 for i in 0..<n { if !finite(left[i]) || !finite(right[i]) { return false } }
 if p.bypass { return true }
 for i in 0..<n {
  l, r := left[i], right[i]
  for b in 0..<d.stages {
   l = dsp.biquad_run(&p.filters[slot(b, 0)], l)
   r = dsp.biquad_run(&p.filters[slot(b, 1)], r)
  }
  left[i], right[i] = l, r
 }
 return true
}
