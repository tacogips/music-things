package main

import delay ".."
import "core:fmt"
import "core:math"
import "core:strings"

// Emits a command script for run.py. Each `process` line is followed by the
// production result; run.py replays the same controls on the pinned Rust host.

finite_block :: proc(l, r: []f32) {
 for i in 0..<len(l) {
  assert(!math.is_nan(l[i]) && !math.is_inf(l[i]))
  assert(!math.is_nan(r[i]) && !math.is_inf(r[i]))
 }
}

block :: proc(p: ^delay.Processor, l, r: []f32) {
 fmt.printf("process %d", len(l))
 for i in 0..<len(l) { fmt.printf(" %.9g %.9g", l[i], r[i]) }
 fmt.println()
 assert(delay.process(p, l, r))
 finite_block(l, r)
 fmt.printf("result %d", len(l))
 for i in 0..<len(l) { fmt.printf(" %.9g %.9g", l[i], r[i]) }
 fmt.println()
}

// Sets a control on the production processor and an identical twin; the host
// replays the printed command.
set_both :: proc(p, twin: ^delay.Processor, i: int, v: f32, quiet := false) {
 assert(delay.set(p, i, v))
 if twin != nil { assert(delay.set(twin, i, v)) }
 if !quiet { fmt.printf("set %d %.9g\n", i, v) }
}

// Signed Time Align edit: positive delays right, negative delays left.
signed_both :: proc(p, twin: ^delay.Processor, ms: f32, quiet := false) {
 assert(delay.set_signed_ms(p, ms))
 if twin != nil { assert(delay.set_signed_ms(twin, ms)) }
 if !quiet {
  fmt.printf("set 0 %.9g\n", max(-ms, 0))
  fmt.printf("set 1 %.9g\n", max(ms, 0))
 }
}

peak :: proc(x: []f32, a, b: int) -> f32 {
 m: f32
 for i in max(a, 0)..<min(b, len(x)) { m = max(m, abs(x[i])) }
 return m
}

// Mode 5 reaches the wet minima and mode 6 the low-tone, high-feedback
// maxima. Time Align uses the signed API in both directions.
extreme_controls :: proc(p, twin: ^delay.Processor, kind: delay.Kind, mode: int) {
 d, _ := delay.describe(kind)
 if kind == .Time_Align {
  signed_both(p, twin, 20 if mode == 5 else -20)
  return
 }
 for def, i in d.params[:d.count] {
  value := def.default_value
  if mode == 5 && strings.has_prefix(def.name, "time") { value = def.minimum }
  if mode == 6 && def.name == "tone" { value = def.minimum }
  if mode == 6 && def.name == "feedback" { value = def.maximum }
  if def.name == "mix" { value = def.maximum }
  set_both(p, twin, i, value)
 }
}

// Requires an impulse of 1 at left[0] and -0.5 at right[17].
assert_extreme :: proc(kind: delay.Kind, rate: f32, mode: int, l, r: []f32) {
 rt := int(rate)
 switch kind {
 case .Time_Align:
  off := int(math.round(f32(0.02)*rate))
  if mode == 5 {
   assert(peak(l, 0, 3) > 0.9 && peak(l, 5, off-3) < 1e-6)
   assert(peak(r, 17+off-2, 17+off+3) > 0.4 && peak(r, 0, 17+off-3) < 1e-6)
  } else {
   assert(peak(l, off-2, off+3) > 0.9 && peak(l, 0, off-3) < 1e-6)
   assert(peak(r, 15, 22) > 0.4 && peak(r, 25, len(r)) < 1e-6)
  }
 case .Delay, .Ping_Pong:
  // Ping-pong crosses channels; plain delay keeps them.
  first, second := l, r
  if kind == .Ping_Pong { first, second = r, l }
  if mode == 5 {
   assert(peak(first, 0, 4) > 0.9 && peak(second, 17, 21) > 0.4)
  } else {
   t := rt/4
   assert(peak(first, t-2, t+4) > 0.9 && peak(second, t+15, t+21) > 0.4)
   echo := peak(first, 2*t-2, 2*t+16)
   assert(echo > 0.01 && echo < 0.5)
  }
 case .Multitap:
  if mode == 5 {
   assert(peak(l, 0, 4) > 0.9 && peak(r, 17, 21) > 0.4)
  } else {
   t1 := rt/8
   assert(peak(l, t1-2, t1+4) > 0.7 && peak(r, t1+15, t1+21) > 0.35)
   assert(peak(l, rt/2-2, rt/2+4) > 0.15)
  }
 }
}

// Prints and applies control stage s. Quiet twins receive the same values.
stage :: proc(p, twin: ^delay.Processor, kind: delay.Kind, s: int, quiet := false) {
 switch kind {
 case .Delay, .Ping_Pong:
  switch s {
  case 0: set_both(p, twin, 0, 0.01, quiet); set_both(p, twin, 1, 0.5, quiet); set_both(p, twin, 2, 3000, quiet); set_both(p, twin, 3, 0.6, quiet)
  case 1: set_both(p, twin, 0, 0.013, quiet); set_both(p, twin, 1, 0.7, quiet); set_both(p, twin, 2, 1000, quiet)
  case: set_both(p, twin, 1, 0.2, quiet); set_both(p, twin, 3, 0.8, quiet)
  }
 case .Multitap:
  switch s {
  case 0:
   set_both(p, twin, 0, 0.004, quiet); set_both(p, twin, 2, 0.007, quiet); set_both(p, twin, 4, 0.011, quiet)
   set_both(p, twin, 6, 0.017, quiet); set_both(p, twin, 8, 0.5, quiet); set_both(p, twin, 9, 0.6, quiet)
  case 1: set_both(p, twin, 0, 0.005, quiet); set_both(p, twin, 1, 0.5, quiet); set_both(p, twin, 8, 0.7, quiet)
  case: set_both(p, twin, 8, 0.2, quiet); set_both(p, twin, 9, 0.8, quiet)
  }
 case .Time_Align:
  edits := [3]f32{-5, 7, -3}
  signed_both(p, twin, edits[s], quiet)
 }
}

fill :: proc(l, r: []f32, pattern: int) {
 for i in 0..<len(l) {
  l[i], r[i] = 0, 0
  if pattern == 0 {
   if i == 0 { l[i] = 1 }
   if i == 17 { r[i] = -0.5 }
  } else if pattern == 2 {
   l[i] = f32((i*17)%101-50)/50
   r[i] = f32((i*29)%97-48)/48
  }
 }
}

// Persistent render across live edits, bypass/resume, wraps and reset.
live :: proc(kind: delay.Kind, rate: f32, n: int, count: int) {
 scratch := make([]f32, n); twin_scratch := make([]f32, n)
 p, twin: delay.Processor
 assert(delay.prepare(&p, kind, rate, scratch)); assert(delay.prepare(&twin, kind, rate, twin_scratch))
 fmt.printf("init %d %.9g %d %d\n", int(kind), rate, n, count)
 d, _ := delay.describe(kind)
 for def in d.params[:d.count] {
  unit := def.unit; if unit == "" { unit = "-" }
  fmt.printf("meta %s %.9g %.9g %.9g %s\n", def.name, def.default_value, def.minimum, def.maximum, unit)
 }
 l := make([]f32, n+64); r := make([]f32, n+64)
 run :: proc(p: ^delay.Processor, l, r: []f32, frames, pattern: int) -> ([]f32, []f32) {
  fill(l[:frames], r[:frames], pattern)
  block(p, l[:frames], r[:frames])
  return l[:frames], r[:frames]
 }
 stage(&p, nil, kind, 0)
 run(&p, l, r, 41, 0)
 stage(&p, nil, kind, 1)
 run(&p, l, r, 53, 1)
 // Bypass returns the dry block exactly, and the pending tail resumes after it.
 assert(delay.set_bypass(&p, true)); fmt.println("bypass 1")
 stage(&p, nil, kind, 2)
 dry_l := make([]f32, 29); dry_r := make([]f32, 29)
 fill(dry_l, dry_r, 2)
 ol, orr := run(&p, l, r, 29, 2)
 for i in 0..<29 { assert(ol[i] == dry_l[i] && orr[i] == dry_r[i]) }
 assert(delay.set_bypass(&p, false)); fmt.println("bypass 0")
 tail_l, tail_r := run(&p, l, r, 1000, 1)
 assert(peak(tail_l, 0, 1000) > 1e-3 || peak(tail_r, 0, 1000) > 1e-3)
 run(&p, l, r, n/2+37, 2)
 run(&p, l, r, n+11, 0)
 // Reset restores a fresh state while keeping controls.
 assert(delay.reset(&p)); fmt.println("reset")
 for s in 0..<3 { stage(&twin, nil, kind, s, true) }
 tl := make([]f32, 300); tr := make([]f32, 300)
 fill(tl, tr, 0)
 assert(delay.process(&twin, tl, tr))
 rl, rr := run(&p, l, r, 300, 0)
 for i in 0..<300 { assert(rl[i] == tl[i] && rr[i] == tr[i]) }
 delete(tl); delete(tr); delete(dry_l); delete(dry_r)
 delete(l); delete(r); delete(scratch); delete(twin_scratch)
}

main :: proc() {
 for k in 0..<4 {
  kind := delay.Kind(k)
  d, ok := delay.describe(kind); assert(ok)
  rates := [2]f32{32000, 48000}
  for rate in rates {
   n, valid := delay.scratch_len(kind, rate); assert(valid && n > 0)
   live(kind, rate, n, d.count)
   for mode in 0..<7 {
    scratch := make([]f32, n)
    p: delay.Processor
    twin: delay.Processor
    twin_scratch := make([]f32, n)
    assert(delay.prepare(&p, kind, rate, scratch))
    assert(delay.prepare(&twin, kind, rate, twin_scratch))
    fmt.printf("init %d %.9g %d %d\n", k, rate, n, d.count)
    for def in d.params[:d.count] {
     unit := def.unit; if unit == "" { unit = "-" }
     fmt.printf("meta %s %.9g %.9g %.9g %s\n", def.name, def.default_value, def.minimum, def.maximum, unit)
    }
    if mode >= 5 {
     extreme_controls(&p, &twin, kind, mode)
    } else if mode != 0 {
     for def, i in d.params[:d.count] {
      value := def.minimum
      if mode == 2 { value = def.maximum }
      if mode >= 3 { value = def.default_value }
      if mode == 4 && (def.name == "time" || def.name == "time-1") { value = 1.5/rate }
      set_both(&p, &twin, i, value)
     }
    }
    total := 3*(n/2)+64
    l := make([]f32, total); r := make([]f32, total)
    fill(l, r, 2 if mode == 3 else 0)
    twin_l := make([]f32, total); twin_r := make([]f32, total)
    copy(twin_l, l); copy(twin_r, r)
    assert(delay.process(&twin, twin_l, twin_r))
    points := [5]int{0, 1, 37, n/2+1, total}
    for b in 0..<4 {
     a, z := points[b], points[b+1]
     block(&p, l[a:z], r[a:z])
     // Partitioning must preserve every sample exactly.
     for i in a..<z { assert(l[i] == twin_l[i] && r[i] == twin_r[i]) }
    }
    if mode >= 5 { assert_extreme(kind, rate, mode, l, r) }
    delete(twin_l); delete(twin_r); delete(twin_scratch)
    delete(l); delete(r); delete(scratch)
   }
  }
 }
}
