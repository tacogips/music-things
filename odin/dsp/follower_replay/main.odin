package main

import dsp ".."
import q "../../../vendor/raven/quint-odin"
import "core:fmt"
import "core:os"

get_int :: proc(row: q.Record, name: string) -> (int, bool) {
 v, found := q.record_get(row, name)
 if !found { return 0, false }
 n, err := q.expect_int(v, int)
 return n, err == nil
}

replay :: proc(path: string) -> bool {
 trace: q.Trace
 decode_err, io_err := q.read_trace(&trace, path, context.allocator)
 if decode_err != nil || io_err != nil {
  fmt.eprintfln("%s: unable to read ITF trace", path)
  return false
 }
 defer q.destroy_trace(&trace)
 if len(trace.states) == 0 { fmt.eprintfln("%s: empty trace", path); return false }
 follower: dsp.Follower
 for state, step in trace.states {
  row, ok := state.(q.Record)
  if !ok { fmt.eprintfln("%s step %d: expected record", path, step); return false }
  op_value, found := q.record_get(row, "op")
  op, op_err := q.expect_string(op_value)
  input, input_ok := get_int(row, "input")
  previous, previous_ok := get_int(row, "previous")
  level, level_ok := get_int(row, "level")
  result, result_ok := get_int(row, "result")
  count, count_ok := get_int(row, "count")
  if !found || op_err != nil || !input_ok || !previous_ok || !level_ok || !result_ok || !count_ok {
   fmt.eprintfln("%s step %d: missing or invalid follower fields", path, step); return false
  }
  if count != step || count > 4 || previous != int(follower.env * 256) {
   fmt.eprintfln("%s step %d: inconsistent count or previous level", path, step); return false
  }
  output: f32
  if step == 0 {
   if op != "init" || input != 0 { fmt.eprintfln("%s step %d: invalid initialization", path, step); return false }
  } else {
   switch op {
   case "update":
    if input != -2 && input != 0 && input != 2 { fmt.eprintfln("%s step %d: invalid input", path, step); return false }
    output = dsp.follower_run(&follower, f32(input), 0.5, 0.25)
   case "reset":
    if input != 0 { fmt.eprintfln("%s step %d: invalid reset input", path, step); return false }
    follower = dsp.Follower{}
   case:
    fmt.eprintfln("%s step %d: invalid operation %s", path, step, op); return false
   }
  }
  if follower.env * 256 != f32(level) || output * 256 != f32(result) {
   fmt.eprintfln("%s step %d: level or result mismatch (%s)", path, step, op); return false
  }
 }
 return true
}

main :: proc() {
 if len(os.args) < 2 { fmt.eprintfln("usage: %s TRACE...", os.args[0]); os.exit(2) }
 for path in os.args[1:] { if !replay(path) { os.exit(1) } }
 fmt.printfln("Replayed %d traces", len(os.args)-1)
}
