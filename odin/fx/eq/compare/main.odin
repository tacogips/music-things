package main
import eq ".."
import "core:fmt"
import "core:math"

main :: proc() {
 for k in 0..<10 {
  d, ok := eq.describe(eq.Kind(k)); assert(ok)
  fmt.printf("init %s\nmeta\nexpect-meta %d", d.name, d.count)
  for p in d.params[:d.count] {
   unit := p.unit; if unit == "" { unit = "-" }
   fmt.printf(" %s %.9g %.9g %.9g %s", p.name, p.default_value, p.minimum, p.maximum, unit)
  }
  fmt.println()
  rates := [2]f32{32000, 48000}
  splits := [5]int{0, 1, 37, 256, 1025}
  for rate in rates {
   for mode in 0..<3 {
    for signal in 0..<2 {
     for split in splits {
      p: eq.Processor; assert(eq.prepare(&p, eq.Kind(k), rate))
      fmt.printf("init %s\n", d.name)
      if mode == 1 {
       for def, i in d.params[:d.count] {
        value := def.minimum + (def.maximum-def.minimum)*f32(0.3+f32(i%3)*0.2)
        if d.name == "narrow" && i == 1 { value = def.minimum }
        if d.name == "loudness-eq" { value = def.maximum }
        if def.name == "cutoff" { value = def.maximum }
        assert(eq.set(&p, i, value)); fmt.printf("set %d %.9g\n", i, value)
       }
      }
      l, r: [4096]f32
      for i in 0..<4096 {
       if signal == 0 { if i == 0 { l[i] = 1 }; if i == 17 { r[i] = -0.5 } } else {
        x := f32(i)/4096
        l[i] = 0.3*math.sin(2*math.PI*f32(i)*(0.002+0.2*x))
        r[i] = 0.2*math.sin(2*math.PI*f32(i)*(0.003+0.13*x))
       }
      }
      start := 0
      for start < 4096 {
       end := 4096
       if split > start { end = split }
       if mode == 2 && start < 37 && end > 37 { end = 37 }
       if mode == 2 && start == 37 {
        for def, i in d.params[:d.count] {
         value := def.minimum + (def.maximum-def.minimum)*f32(0.3+f32(i%3)*0.2)
         if d.name == "narrow" && i == 1 { value = def.minimum }
         if def.name == "cutoff" { value = def.maximum }
         assert(eq.set(&p, i, value)); fmt.printf("set %d %.9g\n", i, value)
        }
       }
       fmt.printf("process %.9g %d", rate, end-start)
       for i in start..<end { fmt.printf(" %.9g %.9g", l[i], r[i]) }
       fmt.println()
       assert(eq.process(&p, l[start:end], r[start:end]))
       fmt.printf("result %d", end-start)
       for i in start..<end { fmt.printf(" %.9g %.9g", l[i], r[i]) }
       fmt.println()
       start = end
      }
     }
    }
   }
  }
 }
}
