package delay

import "core:math"
import dsp "../../dsp"

// The caller keeps the borrowed workspace stable and exclusive until retirement
// or successful reprepare. A live Processor must not be copied or shared.
// Reprepare requires disjoint storage and releases the previous workspace loan.
// Reset clears histories and heads while retaining controls and bypass. Processing
// requires disjoint planar buffers that do not overlap the processor or workspace.
Processor :: struct {
 ready: bool,
 kind: Kind,
 rate: f32,
 bypass: bool,
 values: [10]f32,
 workspace: []f32,
 lines: [2]dsp.Delay_Line,
 poles: [2]dsp.One_Pole,
 taps: [4]f32,
 coefficient: f32,
}

finite :: proc(x: f32) -> bool { return !math.is_nan(x) && !math.is_inf(x) }

scratch_len :: proc(kind: Kind, rate: f32) -> (int, bool) {
 _, ok := describe(kind)
 if !ok || !finite(rate) || rate < 8000 || rate > 96000 { return 0, false }
 if kind == .Time_Align {
  scale: f32 = 2.0 * f32(0.02)
  return int(scale * rate) + 4, true
 }
 return int(f32(2.0 * 2.0) * rate), true
}

@(private)
overlap :: proc(a: rawptr, an: uintptr, b: rawptr, bn: uintptr) -> bool {
 if an == 0 || bn == 0 { return false }
 x, y := uintptr(a), uintptr(b)
 return (y-x < an) if x <= y else (x-y < bn)
}

prepare :: proc(p: ^Processor, kind: Kind, rate: f32, scratch: []f32) -> bool {
 n, ok := scratch_len(kind, rate)
 if p == nil || !ok || len(scratch) < n || raw_data(scratch) == nil { return false }
 bytes := uintptr(n)*size_of(f32)
 start := uintptr(raw_data(scratch))
 if start > max(uintptr)-bytes || overlap(raw_data(scratch), bytes, p, size_of(Processor)) { return false }
 if p.ready && overlap(raw_data(scratch), bytes, raw_data(p.workspace), uintptr(len(p.workspace))*size_of(f32)) { return false }
 d, _ := describe(kind)
 candidate := Processor{ready = true, kind = kind, rate = rate, workspace = scratch[:n]}
 for i in 0..<d.count { candidate.values[i] = d.params[i].default_value }
 cursor := 0
 candidate.lines[0] = dsp.carve(&cursor, n, n/2)
 candidate.lines[1] = dsp.carve(&cursor, n, n-n/2)
 configure(&candidate)
 for &sample in candidate.workspace { sample = 0 }
 p^ = candidate
 return true
}

// Derived values are updated only when controls change.
configure :: proc(p: ^Processor) {
 switch p.kind {
 case .Delay, .Ping_Pong:
  p.taps[0] = max(f32(1), p.values[0]*p.rate)
  p.coefficient = dsp.one_pole_coef(p.values[2], p.rate)
 case .Multitap:
  for i in 0..<4 { p.taps[i] = max(f32(1), p.values[2*i]*p.rate) }
 case .Time_Align:
  for i in 0..<2 { p.taps[i] = max(f32(1), p.values[i]*f32(0.001)*p.rate) }
 }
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

set_signed_ms :: proc(p: ^Processor, value: f32) -> bool {
 if p == nil || !p.ready || p.kind != .Time_Align || !finite(value) || value < -20 || value > 20 { return false }
 p.values[0], p.values[1] = max(-value, 0), max(value, 0)
 configure(p)
 return true
}

set_bypass :: proc(p: ^Processor, bypass: bool) -> bool {
 if p == nil || !p.ready { return false }
 p.bypass = bypass
 return true
}

reset :: proc(p: ^Processor) -> bool {
 if p == nil || !p.ready { return false }
 for &sample in p.workspace { sample = 0 }
 for &line in p.lines { line.position = 0 }
 p.poles = {}
 return true
}

// Process borrows disjoint planar channels and validates the entire block first.
process :: proc(p: ^Processor, left, right: []f32) -> bool {
 if p == nil || !p.ready || len(left) != len(right) { return false }
 n := len(left)
 if uintptr(n) > max(uintptr)/size_of(f32) { return false }
 bytes := uintptr(n)*size_of(f32)
 if n > 0 && (raw_data(left) == nil || raw_data(right) == nil) { return false }
 if uintptr(raw_data(left)) > max(uintptr)-bytes || uintptr(raw_data(right)) > max(uintptr)-bytes { return false }
 wb := uintptr(len(p.workspace))*size_of(f32)
 if overlap(raw_data(left), bytes, raw_data(right), bytes) || overlap(raw_data(left), bytes, p, size_of(Processor)) || overlap(raw_data(right), bytes, p, size_of(Processor)) || overlap(raw_data(left), bytes, raw_data(p.workspace), wb) || overlap(raw_data(right), bytes, raw_data(p.workspace), wb) { return false }
 for i in 0..<n { if !finite(left[i]) || !finite(right[i]) { return false } }
 if p.bypass { return true }
 for i in 0..<n {
  dry := [2]f32{left[i], right[i]}
  wet: [2]f32
  switch p.kind {
  case .Delay, .Ping_Pong:
   for c in 0..<2 { wet[c] = dsp.read(&p.lines[c], p.workspace, p.taps[0]) }
   for c in 0..<2 {
    input := dry[c]
    if p.kind == .Ping_Pong { input = dry[1-c] }
    filtered := dsp.one_pole_lp(&p.poles[c], wet[c], p.coefficient)
    dsp.write(&p.lines[c], p.workspace, input + p.values[1]*filtered)
   }
  case .Multitap:
   for c in 0..<2 {
    for tap in 0..<4 { wet[c] += p.values[2*tap+1]*dsp.read(&p.lines[c], p.workspace, p.taps[tap]) }
   }
   for c in 0..<2 { dsp.write(&p.lines[c], p.workspace, dry[c]+(wet[c]/4)*p.values[8]) }
  case .Time_Align:
   for c in 0..<2 {
    dsp.write(&p.lines[c], p.workspace, dry[c])
    wet[c] = dsp.read(&p.lines[c], p.workspace, p.taps[c])
   }
  }
  mix: f32 = 1
  switch p.kind { case .Delay, .Ping_Pong: mix = p.values[3]; case .Multitap: mix = p.values[9]; case .Time_Align: }
  if mix == 0 { left[i], right[i] = dry[0], dry[1] } else if mix == 1 { left[i], right[i] = wet[0], wet[1] } else {
   left[i] = dry[0]*(1-mix)+wet[0]*mix
   right[i] = dry[1]*(1-mix)+wet[1]*mix
  }
 }
 return true
}
