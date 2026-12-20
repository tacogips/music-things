package analyzer

import "core:math"
import dsp "../../dsp"

Kind :: enum { Level, Spectrum, Spectrogram, Note_Spectrogram, Oscilloscope, Pitch_Meter, Stereo_Meter }
Config :: struct { kind: Kind, base: int, sample_rate: f32, max_frames: int, window: f32, stride: int }
Workspace :: struct { plan: dsp.FFT_Plan, input, re, im: [512]f32, magnitudes: [256]f32 }
State :: struct {
 config: Config,
 workspace: ^Workspace,
 initialized: bool,
 coefficient: f32,
 filters: [5]f32,
 peak: f32,
 next_slot, phase, history_position: int,
 history: [512]f32,
 clamped: u64,
}
Status :: struct { clamped: u64, next_slot, phase, history_position: int }
cells :: proc(k: Kind) -> int {
 switch k {
 case .Level, .Pitch_Meter: return 2
 case .Stereo_Meter: return 3
 case .Spectrum: return 32
 case .Spectrogram: return 513
 case .Note_Spectrogram: return 97
 case .Oscilloscope: return 257
 }
 return 0
}
@(private) finite :: proc(x: f32) -> bool { return x == x && math.abs(x) <= 3.402823466e38 }
@(private) spectral :: proc(k: Kind) -> bool { return k == .Spectrum || k == .Spectrogram || k == .Note_Spectrogram || k == .Pitch_Meter }
@(private) overlap :: proc(a: rawptr, an: uintptr, b: rawptr, bn: uintptr) -> bool {
 if an == 0 || bn == 0 { return false }
 x, y := uintptr(a), uintptr(b)
 return (y-x < an) if x <= y else (x-y < bn)
}
@(private) valid_range :: proc(p: rawptr, n: int) -> bool {
 if n < 0 || uintptr(n) > max(uintptr)/4 { return false }
 if n == 0 { return true }
 return p != nil && uintptr(p) <= max(uintptr)-uintptr(n)*4
}
init :: proc(s: ^State, config: Config, workspace: ^Workspace = nil) -> bool {
 if s == nil || cells(config.kind) == 0 || config.base < 0 || config.max_frames < 0 || config.max_frames > 2147483647 || !finite(config.sample_rate) || config.sample_rate <= 0 { return false }
 c := config
 if c.window == 0 { c.window = 0.3 }
 if c.stride == 0 { c.stride = 1 }
 if !finite(c.window) || c.window < 0.01 || c.window > 5 || c.stride < 1 || c.stride > 64 { return false }
 if spectral(c.kind) && workspace == nil { return false }
 if workspace != nil && overlap(s, size_of(State), workspace, size_of(Workspace)) { return false }
 seconds := c.window if c.kind == .Level else f32(0.3)
 product := f64(seconds)*f64(c.sample_rate)
 a: f32
 if product > 3.402823466e38 { a = 0 } else if product < 1.17549435e-38 { a = 1 } else { a = 1-math.exp(-1/(seconds*c.sample_rate)) }
 if spectral(c.kind) && !dsp.fft_prepare(&workspace.plan, 512) { return false }
 s^ = State{config = c, workspace = workspace, initialized = true, coefficient = a}
 return true
}
reset :: proc(s: ^State) -> bool {
 if s == nil || !s.initialized { return false }
 c, w, a := s.config, s.workspace, s.coefficient
 s^ = State{config = c, workspace = w, initialized = true, coefficient = a}
 return true
}
status :: proc(s: ^State) -> Status {
 if s == nil || !s.initialized { return {} }
 return {s.clamped, s.next_slot, s.phase, s.history_position}
}
process :: proc(s: ^State, left, right: []f32, table: []f32) -> bool {
 if s == nil || !s.initialized { return false }
 if spectral(s.config.kind) && (s.workspace == nil || dsp.fft_len(&s.workspace.plan) != 512) { return false }
 n := min(len(left), len(right))
 if n > s.config.max_frames || !valid_range(raw_data(left), len(left)) || !valid_range(raw_data(right), len(right)) || !valid_range(raw_data(table), len(table)) { return false }
 lp, rp, tp := rawptr(raw_data(left)), rawptr(raw_data(right)), rawptr(raw_data(table))
 lb, rb, tb := uintptr(len(left))*4, uintptr(len(right))*4, uintptr(len(table))*4
 if overlap(s, size_of(State), lp, lb) || overlap(s, size_of(State), rp, rb) || overlap(s, size_of(State), tp, tb) || overlap(tp, tb, lp, lb) || overlap(tp, tb, rp, rb) { return false }
 if s.workspace != nil && (overlap(s.workspace, size_of(Workspace), lp, lb) || overlap(s.workspace, size_of(Workspace), rp, rb) || overlap(s.workspace, size_of(Workspace), tp, tb) || overlap(s.workspace, size_of(Workspace), s, size_of(State))) { return false }
 for i in 0..<n { if !finite(left[i]) || !finite(right[i]) || math.abs(left[i]) > 1e6 || math.abs(right[i]) > 1e6 { return false } }
 available := 0
 if s.config.base < len(table) { available = min(cells(s.config.kind), len(table)-s.config.base) }
 if available < cells(s.config.kind) && s.clamped < max(u64) { s.clamped += 1 }
 out := table[s.config.base:s.config.base+available] if available > 0 else table[:0]
 a := s.coefficient
 #partial switch s.config.kind {
 case .Spectrum, .Spectrogram, .Note_Spectrogram, .Pitch_Meter:
  for i in 0..<n {
   s.history[s.history_position] = 0.5*(left[i]+right[i])
   s.history_position = (s.history_position+1)%512
  }
  w := s.workspace
  for i in 0..<512 { w.input[i] = s.history[(s.history_position+i)%512] }
  _ = dsp.fft_magnitudes(&w.plan, w.input[:], w.re[:], w.im[:], w.magnitudes[:])
  mags := w.magnitudes[:]
  #partial switch s.config.kind {
  case .Spectrum, .Spectrogram:
   start := 0
   if s.config.kind == .Spectrogram {
    start = s.next_slot*32
    if len(out)>512 { out[512] = f32(s.next_slot) }
    s.next_slot = (s.next_slot+1)%16
   }
   for b in 0..<32 {
    lo := int(math.pow(f32(256), f32(b)/32))
    hi := max(lo+1, int(math.pow(f32(256), f32(b+1)/32)))
    value: f32
    for k in max(lo, 1)..<min(hi, 256) { value = max(value, mags[k]) }
    if start+b < len(out) { out[start+b] = value }
   }
  case .Note_Spectrogram:
   acc: [12]f32
   for k in 1..<256 {
    f := f32(k)*(s.config.sample_rate/512)
    if f >= 27.5 && f <= 5000 {
     midi := 69+12*math.log2(f/440)
     pc := int(math.round(midi))%12
     if pc < 0 { pc += 12 }
     acc[pc] += mags[k]*mags[k]
    }
   }
   start := s.next_slot*12
   for i in 0..<12 { if start+i < len(out) { out[start+i] = math.sqrt(acc[i]) } }
   if len(out)>96 { out[96] = f32(s.next_slot) }
   s.next_slot = (s.next_slot+1)%8
  case .Pitch_Meter:
   best := 1
   total: f32
   for k in 1..<256 { total += mags[k]; if mags[k] > mags[best] { best = k } }
   peak := mags[best]
   c: f32
   if best+1 < 256 { c = mags[best+1] }
   denom := mags[best-1]-2*peak+c
   shift: f32
   if math.abs(denom)>1e-12 { shift = clamp(0.5*(mags[best-1]-c)/denom, -0.5, 0.5) }
   if len(out)>0 { out[0] = f32((f64(best)+f64(shift))*f64(s.config.sample_rate)/512) if peak>1e-6 else 0 }
   if len(out)>1 { out[1] = clamp(peak/total, 0, 1) if total>1e-9 else 0 }
  }
 case .Level:
  peak := s.peak * math.pow(1-a, f32(n))
  for i in 0..<n { m := 0.5*(left[i]+right[i]); s.filters[0] += a*(m*m-s.filters[0]); peak = max(peak, math.abs(m)) }
  s.peak = peak
  if len(out) > 0 { out[0] = math.sqrt(max(s.filters[0], 0)) }
  if len(out) > 1 { out[1] = peak }
 case .Stereo_Meter:
  for i in 0..<n {
   x, y := left[i], right[i]; m, side := 0.5*(x+y), 0.5*(x-y)
   v := [5]f32{x*y, x*x, y*y, m*m, side*side}
   for j in 0..<5 { s.filters[j] += a*(v[j]-s.filters[j]) }
  }
  xx, yy := max(s.filters[1], 0), max(s.filters[2], 0)
  mm, ss := max(s.filters[3], 0), max(s.filters[4], 0)
  corr, width, bal: f32
  norm := math.sqrt(xx*yy)
  if norm > 1e-12 { corr = clamp(s.filters[0]/norm, -1, 1) }
  if mm+ss > 1e-12 { width = ss/(mm+ss) }
  if xx+yy > 1e-12 { bal = (yy-xx)/(xx+yy) }
  if len(out)>0 { out[0]=corr }; if len(out)>1 { out[1]=width }; if len(out)>2 { out[2]=bal }
 case .Oscilloscope:
  for i in 0..<n { s.phase += 1; if s.phase >= s.config.stride { s.phase = 0; if s.next_slot < len(out) { out[s.next_slot] = 0.5*(left[i]+right[i]) }; s.next_slot = (s.next_slot+1)%256 } }
  if len(out)>256 { out[256]=f32(s.next_slot) }
 }
 return true
}
