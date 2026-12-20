package main

import analyzer ".."
import "core:encoding/json"
import "core:fmt"
import "core:os"

Row :: struct {
 op: string,
 size, slot, history, clamped, write_start, write_end, cursor: int,
 valid, cursor_written: bool,
}

main :: proc() {
 if len(os.args) != 2 { fmt.eprintln("usage: replay normalized-trace.json"); os.exit(2) }
 data, err := os.read_entire_file(os.args[1], context.allocator)
 if err != nil { fmt.eprintln("cannot read trace"); os.exit(2) }
 defer delete(data)
 rows: []Row
 if json.unmarshal(data, &rows) != nil || len(rows) == 0 { fmt.eprintln("invalid trace"); os.exit(2) }
 defer delete(rows)
 state: analyzer.State
 workspace: analyzer.Workspace
 assert(analyzer.init(&state, {kind = .Spectrogram, sample_rate = 48000, max_frames = 1}, &workspace))
 table, expected: [513]f32
 for &v in table { v = -1 }
 for &v in expected { v = -1 }
 sample := [1]f32{0}
 for row, step in rows {
  if row.size < 0 || row.size > 513 || row.write_start < 0 || row.write_start > 512 || row.write_end < row.write_start || row.write_end > 512 { fmt.eprintln("invalid trace bounds", step); os.exit(2) }
  switch row.op {
  case "init": if step != 0 { os.exit(2) }
  case "reset": if step == 0 || !analyzer.reset(&state) { os.exit(2) }
  case "process":
   if step == 0 { os.exit(2) }
   // Fresh nonzero cells make every write observable, including ring reuse.
   for i in 0..<512 { table[i] = f32(-1000-step); expected[i] = table[i] }
   sample[0] = row.valid ? 0 : 1000001
   result := analyzer.process(&state, sample[:], sample[:], table[:row.size])
   if result != row.valid { fmt.eprintln("process result mismatch", step); os.exit(1) }
  case: fmt.eprintln("invalid operation", step); os.exit(2)
  }
  for i in row.write_start..<row.write_end { expected[i] = 0 }
  if row.cursor_written { expected[512] = f32(row.cursor) }
  if analyzer.status(&state) != (analyzer.Status{u64(row.clamped), row.slot, 0, row.history}) { fmt.eprintln("status mismatch", step); os.exit(1) }
  if table[512] != f32(row.cursor) { fmt.eprintln("CURSOR_MISMATCH", step, table[512], row.cursor); os.exit(1) }
  for i in 0..<512 { if table[i] != expected[i] { fmt.eprintln("cell mismatch", step, i); os.exit(1) } }
 }
 fmt.println("trace replay passed")
}
