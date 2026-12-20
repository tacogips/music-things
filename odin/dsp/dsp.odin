package dsp

import "core:math"

// Views borrow their backing storage; the caller keeps it stable while in use.
@(private)
View_Data :: struct { data: []f32, channels: u8, rate: u32 }
Sample_View :: union { View_Data }

sample_view :: proc(data: []f32, channels: u8, rate: u32) -> Sample_View {
 return View_Data{data, channels, rate}
}
channels :: proc(view: Sample_View) -> u8 {
 if v, ok := view.(View_Data); ok { return v.channels }; return 0
}
sample_rate :: proc(view: Sample_View) -> u32 {
 if v, ok := view.(View_Data); ok { return v.rate }; return 0
}
frames :: proc(view: Sample_View) -> int {
 if v, ok := view.(View_Data); ok && v.channels != 0 { return len(v.data) / int(v.channels) }; return 0
}
sample_at :: proc(view: Sample_View, frame, channel: int) -> (f32, bool) {
 if v, ok := view.(View_Data); ok {
  if v.channels != 0 && frame >= 0 && channel >= 0 && channel < int(v.channels) && frame < len(v.data)/int(v.channels) {
   return v.data[frame*int(v.channels)+channel], true
  }
 }; return 0, false
}
Sample_Source :: struct { ctx: rawptr, lookup: proc(rawptr, u32) -> (Sample_View, bool) }
sample :: proc(source: Sample_Source, id: u32) -> (Sample_View, bool) {
 if source.lookup != nil { v, ok := source.lookup(source.ctx, id); if ok { return v, true } }; return {}, false
}

// The arena and descriptor have one mutable owner. Do not rewind a live cursor.
Delay_Line :: struct { offset, length, position: int }
carve :: proc(cursor: ^int, arena_length, want: int) -> Delay_Line {
 if cursor == nil || cursor^ < 0 || arena_length < 0 || want < 0 { return {} }
 start := min(cursor^, arena_length)
 n := min(want, arena_length-start)
 cursor^ = start+n
 return {start, n, 0}
}
capacity :: proc(line: Delay_Line) -> int { return line.length }
@(private)
valid :: proc(line: ^Delay_Line, size: int) -> bool {
 return line != nil && line.offset >= 0 && line.offset <= size && line.length > 0 && line.length <= size-line.offset && line.position >= 0 && line.position < line.length
}
@(private)
finite :: proc(x: f32) -> bool { return !math.is_nan(x) && !math.is_inf(x) }
write :: proc(line: ^Delay_Line, arena: []f32, x: f32) {
 if !valid(line, len(arena)) { return }
 arena[line.offset+line.position] = x if finite(x) else 0
 line.position += 1
 if line.position == line.length { line.position = 0 }
}
tap :: proc(line: ^Delay_Line, arena: []f32, delay: int) -> f32 {
 if !valid(line, len(arena)) { return 0 }
 d := clamp(delay, 1, line.length)
 i := line.position-d if line.position >= d else line.length-(d-line.position)
 x := arena[line.offset+i]
 return x if finite(x) else 0
}
read :: proc(line: ^Delay_Line, arena: []f32, delay: f32) -> f32 {
 if !valid(line, len(arena)) { return 0 }
 d := delay
 if !finite(d) || d < 1 { d = 1 }
 // The exclusive bound is exactly representable in f64, unlike max(int).
 if f64(d) >= f64(u64(1) << (size_of(int)*8-1)) { return tap(line, arena, line.length) }
 i := int(d)
 if i >= line.length { return tap(line, arena, line.length) }
 a := tap(line, arena, i)
 frac := d-f32(i)
 if frac == 0 { return a }
 b := tap(line, arena, i+1)
 result := a+(b-a)*frac
 return result if finite(result) else 0
}
allpass :: proc(line: ^Delay_Line, arena: []f32, x: f32, delay: int, gain: f32) -> f32 {
 if !valid(line, len(arena)) || !finite(x) || !finite(gain) { return 0 }
 delayed := tap(line, arena, delay)
 v := x+gain*delayed
 y := delayed-gain*v
 if !finite(v) || !finite(y) { return 0 }
 write(line, arena, v)
 return y
}
