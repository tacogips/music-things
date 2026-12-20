package main

import fx ".."
import "core:fmt"

main :: proc() {
 for k in 0..<8 {
  rates := [2]f32{44100, 48000}
  for rate in rates {
   e: fx.Effect
   assert(fx.init(&e, fx.Kind(k)))
   d, ok := fx.describe(fx.Kind(k)); assert(ok)
   fmt.printf("init %s\n", d.name)
   fmt.println("meta")
   fmt.printf("expect-meta %d", d.count)
   for p in d.params[:d.count] {
    unit := p.unit; if unit == "" { unit = "-" }
    fmt.printf(" %s %.9g %.9g %.9g %s", p.name, p.default_value, p.minimum, p.maximum, unit)
   }
   fmt.println()
   fmt.println("named unknown 1")
   fmt.printf("expect-write 0")
   for v in e.values[:d.count] { fmt.printf(" %.9g", v) }
   fmt.println()
   for block in 0..<12 {
    if block == 4 { assert(fx.reset(&e)); fmt.println("reset") }
    if d.count > 0 {
     p := d.params[block % d.count]
     v := p.minimum + (p.maximum-p.minimum)*f32(block%3)/2
     assert(fx.set_named(&e, p.name, v))
     fmt.printf("named %s %v\n", p.name, v)
     fmt.printf("expect-write 1")
     for value in e.values[:d.count] { fmt.printf(" %.9g", value) }
     fmt.println()
    }
    n := (block*7)%19
    l, r: [19]f32
    seed := 42 + block
    fmt.printf("process %v %d", rate, n)
    for i in 0..<n {
     l[i] = f32((i*17+block*3)%23-11)/12
     r[i] = f32((i*11+block*5)%19-9)/10
     if block == 8 { l[i] = 0; r[i] = 0 }
     if block == 9 { l[i] = 0; r[i] = 0; if i == 0 { l[i] = 1 }; if i == 2 { r[i] = -0.5 } }
     if block >= 10 {
      seed = (seed*25173+13849)%65536
      l[i] = f32(seed-32768)/32768
      seed = (seed*25173+13849)%65536
      r[i] = f32(seed-32768)/32768
     }
     fmt.printf(" %v %v", l[i], r[i])
    }
    fmt.println()
    split := e
    sl, sr := l, r
    middle := n/2
    assert(fx.process(&split, {rate}, sl[:middle], sr[:middle]))
    assert(fx.process(&split, {rate}, sl[middle:n], sr[middle:n]))
    assert(fx.process(&e, {rate}, l[:n], r[:n]))
    for i in 0..<n { assert(l[i] == sl[i] && r[i] == sr[i]) }
    for i in 0..<len(e.poles) { assert(e.poles[i].z == split.poles[i].z) }
    for i in 0..<len(e.filters) { assert(e.filters[i].z1 == split.filters[i].z1 && e.filters[i].z2 == split.filters[i].z2) }
    fmt.printf("result %d", n)
    for i in 0..<n { fmt.printf(" %.9g %.9g", l[i], r[i]) }
    for p in e.poles { fmt.printf(" %.9g", p.z) }
    for b in e.filters { fmt.printf(" %.9g %.9g", b.z1, b.z2) }
    fmt.println()
   }
  }
 }
}
