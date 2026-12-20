package main

import dsp ".."
import q "../../../vendor/raven/quint-odin"
import "core:fmt"
import "core:os"

integer :: proc(row: q.Record, name: string) -> (int, bool) {
 v, found := q.record_get(row, name)
 if !found { return 0, false }
 n, err := q.expect_int(v, int)
 return n, err == nil
}

boolean :: proc(row: q.Record, name: string) -> (bool, bool) {
 v, found := q.record_get(row, name)
 if !found { return false, false }
 b, ok := v.(bool)
 return b, ok
}

replay :: proc(path: string) -> bool {
 trace: q.Trace
 decode_err, io_err := q.read_trace(&trace, path, context.allocator)
 if decode_err != nil || io_err != nil { return false }
 defer q.destroy_trace(&trace)
 if len(trace.states) == 0 { return false }
 plan: dsp.FFT_Plan
 for state, step in trace.states {
  row, ok := state.(q.Record)
  if !ok { return false }
  value, found := q.record_get(row, "op")
  op, err := q.expect_string(value)
  n, n_ok := integer(row, "n")
  request, req_ok := integer(row, "request")
  mode, mode_ok := integer(row, "mode")
  count, count_ok := integer(row, "count")
  expected, expected_ok := boolean(row, "success")
  preserved, preserved_ok := boolean(row, "preserved")
  if !found || err != nil || !n_ok || !req_ok || !mode_ok || !count_ok || !expected_ok || !preserved_ok || count != step { return false }
  actual := false
  unchanged := true
  if step == 0 {
   if op != "init" { return false }
  } else if op == "prepare" {
   if request != -1 && request != 2 && request != 8 { return false }
   actual = dsp.fft_prepare(&plan, request)
  } else if op == "forward" || op == "inverse" {
   if mode < 0 || mode > 2 { return false }
   size := dsp.fft_len(&plan)
   if size == 0 { size = 2 }
   data: [32]f32
   for i in 0..<len(data) { data[i] = f32(i+1) }
   before := data
   re := data[:size]
   im := data[12:12+size]
   if mode == 1 { re = data[:size-1] }
   if mode == 2 { im = data[1:1+size] }
   if op == "forward" { actual = dsp.fft_forward(&plan, re, im) } else { actual = dsp.fft_inverse(&plan, re, im) }
   for i in 0..<len(data) {
    if transmute(u32)data[i] != transmute(u32)before[i] { unchanged = false }
    if actual && (i >= size && i < 12 || i >= 12+size) && data[i] != before[i] { return false }
   }
  } else { return false }
  if actual != expected || dsp.fft_len(&plan) != n || (preserved != unchanged) {
   fmt.eprintfln("%s step %d: FFT state mismatch (%s)", path, step, op)
   return false
  }
 }
 return true
}

main :: proc() {
 if len(os.args) < 2 { os.exit(2) }
 for path in os.args[1:] { if !replay(path) { os.exit(1) } }
 fmt.printfln("Replayed %d traces", len(os.args)-1)
}
