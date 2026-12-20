package main

import fx ".."
import "core:encoding/json"
import "core:fmt"
import "core:os"

Row :: struct {
 op, name: string,
 inputKind, index, value, kind, a, b, left, right: int,
 ok: bool,
}

main :: proc() {
 if len(os.args) != 2 { fmt.eprintln("usage: replay normalized.json"); os.exit(2) }
 data, err := os.read_entire_file(os.args[1], context.allocator)
 if err != nil { fmt.eprintln("cannot read trace"); os.exit(2) }
 defer delete(data)
 rows: []Row
 if json.unmarshal(data, &rows) != nil || len(rows) == 0 { fmt.eprintln("invalid trace"); os.exit(2) }
 defer delete(rows)
 effect: fx.Effect
 kind := -1
 ok := false
 left, right: f32
 for row, step in rows {
  if step == 0 && row.op != "init" { fmt.eprintln("invalid initial operation"); os.exit(2) }
  switch row.op {
  case "init": if step != 0 { fmt.eprintln("invalid init", step); os.exit(2) }
  case "bind":
   ok = fx.init(&effect, fx.Kind(row.inputKind))
   if ok { kind = row.inputKind }
  case "write": ok = fx.set(&effect, row.index, f32(row.value))
  case "named": ok = fx.set_named(&effect, row.name, f32(row.value))
  case "reset": ok = fx.reset(&effect)
  case "route":
   l, r := [1]f32{f32(row.index)}, [1]f32{f32(row.value)}
   ok = fx.process(&effect, {sample_rate = 48000}, l[:], r[:])
   left, right = l[0], r[0]
  case: fmt.eprintln("invalid operation", step, row.op); os.exit(2)
  }
  if ok != row.ok { fmt.eprintln("mismatch step", step, "ok", ok, row.ok); os.exit(1) }
  if kind != row.kind { fmt.eprintln("mismatch step", step, "kind", kind, row.kind); os.exit(1) }
  a, b: f32
  if kind >= 0 { a, _ = fx.get(&effect, 0); b, _ = fx.get(&effect, 1) }
  if a != f32(row.a) { fmt.eprintln("mismatch step", step, "a", a, row.a); os.exit(1) }
  if b != f32(row.b) { fmt.eprintln("mismatch step", step, "b", b, row.b); os.exit(1) }
  if left != f32(row.left) { fmt.eprintln("mismatch step", step, "left", left, row.left); os.exit(1) }
  if right != f32(row.right) { fmt.eprintln("mismatch step", step, "right", right, row.right); os.exit(1) }
 }
 fmt.println("trace replay passed")
}
