package main

import dsp ".."
import "core:os"
import "core:strings"
import "core:strconv"
import "core:math"
import "core:fmt"

lookup :: proc(ctx: rawptr, id: u32) -> (dsp.Sample_View, bool) {
 data := cast(^[5]f32)ctx
 if id == 7 { return dsp.sample_view(data[:], 2, 48000), true }
 return {}, false
}
number :: proc(s: string) -> f32 {
 v, ok := strconv.parse_f32(s); assert(ok && !math.is_nan(v) && !math.is_inf(v)); return v
}
main :: proc() {
 bytes, err := os.read_entire_file("odin/dsp/oracle/data.csv", context.allocator)
 assert(err == nil)
 defer delete(bytes)
 lines := strings.split_lines(string(bytes)); defer delete(lines)
 data := [5]f32{1, -2, 3, 4, 5}
 source := dsp.Sample_Source{ctx = &data, lookup = lookup}
 mem: [10]f32
 cursor := 0
 line: dsp.Delay_Line
 count := 0
 for row, index in lines {
  if index == 0 || len(row) == 0 { continue }
  fields := strings.split(strings.trim_space(row), ",")
  assert(len(fields) == 13)
  n := int(number(fields[2])); step := int(number(fields[3]))
  x := number(fields[4]); delay := number(fields[5]); gain := number(fields[6])
  expected := number(fields[11]); feedback := number(fields[12])
  result: f32
  switch fields[0] {
  case "frames":
   samples := [7]f32{1,1,1,1,1,1,1}
   result = f32(dsp.frames(dsp.sample_view(samples[:], u8(n), 48000)))
  case "lookup":
   s := source
   if fields[1] == "empty" { s = {} }
   view, ok := dsp.sample(s, u32(step))
   if fields[1] == "empty" { result = 1 if ok else 0 } else { result = f32(dsp.frames(view)) if ok else -1 }
  case "carve":
   mem = {}; cursor = 2; line = dsp.carve(&cursor, n+2, n)
  case "write":
   dsp.write(&line, mem[:n+2], x); result = dsp.tap(&line, mem[:n+2], 1)
  case "tap": result = dsp.tap(&line, mem[:n+2], int(delay))
  case "read": result = dsp.read(&line, mem[:n+2], delay)
  case "allpass":
   if step == 0 { mem = {}; cursor = 2; line = dsp.carve(&cursor, n+2, n) }
   result = dsp.allpass(&line, mem[:n+2], x, int(delay), gain)
   actual_feedback := dsp.tap(&line, mem[:n+2], 1)
   assert(!math.is_nan(actual_feedback) && !math.is_inf(actual_feedback) && math.abs(actual_feedback-feedback) <= 1e-6)
  case: panic("unknown oracle operation")
  }
  if fields[0] != "frames" && fields[0] != "lookup" {
   assert(cursor == int(number(fields[7])) && line.offset == int(number(fields[8])) && dsp.capacity(line) == int(number(fields[9])) && line.position == int(number(fields[10])))
  }
  tolerance: f32 = 0
  if fields[0] == "read" || fields[0] == "allpass" { tolerance = 1e-6 }
  if math.is_nan(result) || math.is_inf(result) || math.abs(result-expected) > tolerance { fmt.eprintf("oracle mismatch at line %d: got %v expected %v\n", index+1, result, expected); os.exit(1) }
  delete(fields)
  count += 1
 }
 assert(count > 0)
}
