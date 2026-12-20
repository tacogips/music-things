package main

import dsp ".."
import q "../../../quint-odin"
import "core:fmt"
import "core:os"

get_int :: proc(r: q.Record, name: string) -> (int, bool) {
 v, found := q.record_get(r, name)
 if !found { return 0, false }
 x, err := q.expect_int(v, int)
 return x, err == nil
}
get_bool :: proc(r: q.Record, name: string) -> (bool, bool) {
 v, found := q.record_get(r, name)
 if !found { return false, false }
 x, err := q.expect_bool(v)
 return x, err == nil
}
map_matches :: proc(r: q.Record, name: string, values: []f32) -> bool {
 v, found := q.record_get(r, name)
 if !found { return false }
 m, ok := v.(q.Map)
 if !ok || len(m) != len(values) { return false }
 seen: [6]bool
 for entry in m {
  k, ke := q.expect_int(entry.key, int)
  x, xe := q.expect_int(entry.value, int)
  if ke != nil || xe != nil || k < 0 || k >= len(values) || seen[k] || f32(x) != values[k] { return false }
  seen[k] = true
 }
 return true
}
history_matches :: proc(r: q.Record, name: string, line: dsp.Delay_Line, slots: []f32) -> bool {
 v, found := q.record_get(r, name)
 if !found { return false }
 xs, ok := v.(q.List)
 if !ok || len(xs) != line.length { return false }
 local_line := line
 for x, i in xs {
  n, err := q.expect_int(x, int)
  if err != nil || f32(n) != dsp.tap(&local_line, slots, i+1) { return false }
 }
 return true
}
replay :: proc(path: string, corrupt := false) -> bool {
 tr: q.Trace
 derr, oerr := q.read_trace(&tr, path, context.allocator)
 if derr != nil || oerr != nil { fmt.eprintfln("%s: unable to read trace", path); return false }
 defer q.destroy_trace(&tr)
 if len(tr.states) == 0 { return false }
 slots: [6]f32
 lines := [2]dsp.Delay_Line{{0, 2, 0}, {2, 3, 0}}
 cursor, offset, grant := 0, 0, 0
 carved: dsp.Delay_Line
 for state, step in tr.states {
  row, row_ok := state.(q.Record)
  if !row_ok { fmt.eprintfln("%s step %d: invalid row", path, step); return false }
  opv, found := q.record_get(row, "op")
  op, oe := q.expect_string(opv)
  line, a := get_int(row, "line"); prefix, b := get_int(row, "prefix"); value, c := get_int(row, "value")
  if !found || oe != nil || !a || !b || !c || prefix < 0 || prefix > 6 || line < 0 || line > 1 || value < 0 || value > 1000000 { fmt.eprintfln("%s step %d: invalid action", path, step); return false }
  before := slots
  result: f32
  oldpos := 0
  ok := false
  if step == 0 {
   if op != "init" || line != 0 || prefix != 6 || value != 0 { return false }
  } else {
   switch op {
   case "carve":
    oldpos = cursor
    carved = dsp.carve(&cursor, prefix, value)
    offset, grant = carved.offset, carved.length
    result = f32(grant)
    ok = grant > 0
   case "carvedWrite":
    oldpos = carved.position
    ok = carved.length > 0
    dsp.write(&carved, slots[:prefix], f32(value))
   case "carvedTap":
    oldpos = carved.position
    ok = carved.length > 0
    result = dsp.tap(&carved, slots[:prefix], value)
   case "write":
    oldpos = lines[line].position
    ok = lines[line].offset + lines[line].length <= prefix
    dsp.write(&lines[line], slots[:prefix], f32(value))
   case "tap":
    oldpos = lines[line].position
    if value != 1 && value != lines[line].length { return false }
    ok = lines[line].offset + lines[line].length <= prefix
    result = dsp.tap(&lines[line], slots[:prefix], value)
   case: return false
   }
  }
  if corrupt && step == 1 { slots[2] += 1 }
  valid := map_matches(row, "slots", slots[:]) && map_matches(row, "before", before[:]) && history_matches(row, "h2", lines[0], slots[:]) && history_matches(row, "h3", lines[1], slots[:])
  names := [7]string{"cursor", "offset", "grant", "p2", "p3", "oldpos", "line"}
  vals := [7]int{cursor, offset, grant, lines[0].position, lines[1].position, oldpos, line}
  for name, i in names { n, good := get_int(row, name); if !good || n != vals[i] { valid = false } }
  expected_result, result_ok := get_int(row, "result")
  if !result_ok || result != f32(expected_result) { valid = false }
  cp, cp_ok := get_int(row, "carvedPos")
  if !cp_ok || cp != carved.position { valid = false }
  model_ok, good := get_bool(row, "ok")
  if !good || model_ok != ok { valid = false }
  if lines[0].offset != 0 || lines[0].length != 2 || lines[1].offset != 2 || lines[1].length != 3 { valid = false }
  if !valid { fmt.eprintfln("%s step %d: state mismatch (%s)", path, step, op); return false }
 }
 return true
}
main :: proc() {
 if len(os.args) < 2 { fmt.eprintfln("usage: %s TRACE...", os.args[0]); os.exit(2) }
 if os.args[1] == "--corrupt" {
  if len(os.args) != 3 || !replay(os.args[2], true) { os.exit(1) }
 } else {
  for path in os.args[1:] { if !replay(path) { os.exit(1) } }
 }
 fmt.printfln("Replayed %d traces", len(os.args)-1)
}
