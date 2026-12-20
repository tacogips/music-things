package main

import delay ".."
import q "../../../../vendor/raven/quint-odin"
import "core:fmt"
import "core:os"

integer :: proc(row: q.Record, name: string) -> (int, bool) {
 v, ok := q.record_get(row, name); if !ok { return 0, false }
 n, err := q.expect_int(v, int); return n, err == nil
}
boolean :: proc(row: q.Record, name: string) -> (bool, bool) {
 v, ok := q.record_get(row, name); if !ok { return false, false }
 b, err := q.expect_bool(v); return b, err == nil
}
fail :: proc(path: string, step: int, field: string) -> bool {
 fmt.eprintfln("%s step %d: %s mismatch or invalid", path, step, field); return false
}
replay :: proc(path: string) -> bool {
 trace: q.Trace
 decode_err, io_err := q.read_trace(&trace, path, context.allocator)
 if decode_err != nil || io_err != nil { return fail(path, 0, "trace") }
 defer q.destroy_trace(&trace)
 if len(trace.states) < 2 { return fail(path, 0, "transitions") }
 p: delay.Processor
 scratch: [2][324]f32
 current := 0
 for state, step in trace.states {
  row, ok := state.(q.Record); if !ok { return fail(path, step, "record") }
  ov, found := q.record_get(row, "op"); op, err := q.expect_string(ov)
  if !found || err != nil { return fail(path, step, "op") }
  kind, a := integer(row, "inputKind"); rate, b := integer(row, "inputRate")
  size, c := integer(row, "inputScratch"); value, d := integer(row, "inputValue")
  bypass, e := boolean(row, "inputBypass"); frames, f := integer(row, "inputFrames")
  valid, g := boolean(row, "inputValid")
  if !a || !b || !c || !d || !e || !f || !g { return fail(path, step, "input") }
  success := true
  if step == 0 {
   if op != "init" || kind != 0 || rate != 0 || size != 0 || value != 0 || bypass || frames != 0 || valid { return fail(path, step, "init") }
  } else {
   switch op {
   case "prepare":
    next := 1-current
    storage := scratch[next][:]
    if size == 0 { storage = storage[:0] } else if size == -1 {
     storage = scratch[current][:]
    } else if size != 324 { return fail(path, step, "inputScratch") }
    success = delay.prepare(&p, delay.Kind(kind), f32(rate), storage)
    if success && size == 324 { current = next }
   case "update": success = delay.set_signed_ms(&p, f32(value))
   case "bypass": success = delay.set_bypass(&p, bypass)
   case "reset": success = delay.reset(&p)
   case "render":
    if frames < 0 || frames > 163 { return fail(path, step, "inputFrames") }
    left, right: [163]f32
    for i in 0..<frames { left[i] = 1; right[i] = -1 }
    n := frames
    if !valid { n = frames + 1; if n > 163 { n = frames - 1 } }
    success = delay.process(&p, left[:frames], right[:n])
   case: return fail(path, step, "op")
   }
  }
  expected, h := boolean(row, "success"); if !h || expected != success { return fail(path, step, "success") }
  ready, i := boolean(row, "ready"); if !i || ready != p.ready { return fail(path, step, "ready") }
  by, j := boolean(row, "bypass"); if !j || by != p.bypass { return fail(path, step, "bypass") }
  v, k := integer(row, "value"); if !k { return fail(path, step, "value") }
  if p.ready {
   l, lo := delay.get(&p, 0); r, ro := delay.get(&p, 1)
   if !lo || !ro || l != 0 || r != f32(v) { return fail(path, step, "value") }
  } else if v != 0 { return fail(path, step, "value") }
  hl, m := integer(row, "headLeft"); if !m || hl != p.lines[0].position { return fail(path, step, "headLeft") }
  hr, n := integer(row, "headRight"); if !n || hr != p.lines[1].position { return fail(path, step, "headRight") }
 }
 return true
}
main :: proc() {
 if len(os.args) < 2 { fmt.eprintfln("usage: %s TRACE...", os.args[0]); os.exit(2) }
 for path in os.args[1:] { if !replay(path) { os.exit(1) } }
 fmt.printfln("Replayed %d traces", len(os.args)-1)
}
