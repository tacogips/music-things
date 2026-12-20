package main

import eq ".."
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
setting :: proc(kind: eq.Kind, value: int) -> (int, f32) {
 d, _ := eq.describe(kind)
 index := 0
 if kind == .Peq || kind == .Tilt { index = 1 }
 if value == 0 { return index, d.params[index].default_value }
 if kind == .Loudness_Eq { return index, -12 }
 if int(kind) < 5 { return index, 2000 }
 return index, 6
}
replay :: proc(path: string) -> bool {
 trace: q.Trace
 decode_err, io_err := q.read_trace(&trace, path, context.allocator)
 if decode_err != nil || io_err != nil { return fail(path, 0, "trace") }
 defer q.destroy_trace(&trace)
 if len(trace.states) == 0 { return fail(path, 0, "trace") }
 p: eq.Processor
 for state, step in trace.states {
  row, ok := state.(q.Record); if !ok { return fail(path, step, "record") }
  ov, found := q.record_get(row, "op"); op, err := q.expect_string(ov)
  if !found || err != nil { return fail(path, step, "op") }
  ik, a := integer(row, "inputKind"); ir, b := integer(row, "inputRate"); iv, c := integer(row, "inputValue"); ib, d := boolean(row, "inputBypass")
  if !a || !b || !c || !d { return fail(path, step, "input") }
  before := p
  success := true
  if step == 0 {
   if op != "init" { return fail(path, step, "op") }
  } else {
   switch op {
   case "prepare": success = eq.prepare(&p, eq.Kind(ik), f32(ir))
   case "update":
    if iv != 0 && iv != 1 { success = eq.set(&p, -1, 0) } else {
     index, value := setting(p.kind, iv); success = eq.set(&p, index, value)
    }
   case "bypass": success = eq.set_bypass(&p, ib)
   case "reset": success = eq.reset(&p)
   case "render":
    left := [1]f32{1}; right := [1]f32{1}
    success = eq.process(&p, left[:], right[:])
   case: return fail(path, step, "op")
   }
  }
  expected_success, e := boolean(row, "success"); if !e || success != expected_success { return fail(path, step, "success") }
  if !success && p != before { return fail(path, step, "rejected state") }
  ready, f := boolean(row, "ready"); if !f || ready != p.ready { return fail(path, step, "ready") }
  kind, g := integer(row, "kind"); if !g || kind != int(p.kind) { return fail(path, step, "kind") }
  rate, h := integer(row, "rate"); if !h || f32(rate) != p.rate { return fail(path, step, "rate") }
  bypass, j := boolean(row, "bypass"); if !j || bypass != p.bypass { return fail(path, step, "bypass") }
  value, k := integer(row, "value"); if !k || (value != 0 && value != 1) { return fail(path, step, "value") }
  if p.ready {
   selected, modeled := setting(p.kind, value)
   description, valid_kind := eq.describe(p.kind)
   if !valid_kind { return fail(path, step, "value") }
   for def, index in description.params[:description.count] {
    expected := def.default_value
    if index == selected { expected = modeled }
    actual, valid := eq.get(&p, index)
    if !valid || actual != expected { return fail(path, step, "value") }
   }
  } else if value != 0 { return fail(path, step, "value") }
  history := false
  for filter in p.filters { if filter.z1 != 0 || filter.z2 != 0 { history = true } }
  expected_history, l := boolean(row, "history"); if !l || history != expected_history { return fail(path, step, "history") }
 }
 return true
}
main :: proc() {
 if len(os.args) < 2 { fmt.eprintfln("usage: %s TRACE...", os.args[0]); os.exit(2) }
 for path in os.args[1:] { if !replay(path) { os.exit(1) } }
 fmt.printfln("Replayed %d traces", len(os.args)-1)
}
