package main

import analyzer ".."
import "core:fmt"
import "core:strings"
import "core:strconv"
foreign import libc "system:c"
foreign libc { getchar :: proc "c" () -> i32 --- }

integer :: proc(s: string) -> int { v, ok := strconv.parse_int(s); assert(ok); return v }
number :: proc(s: string) -> f32 { v, ok := strconv.parse_f32(s); assert(ok); return v }

main :: proc() {
 state: analyzer.State
 workspace: analyzer.Workspace
 table: []f32
 line: [dynamic]u8
 for {
  c := getchar()
  if c >= 0 && c != 10 { append(&line, u8(c)); continue }
  if len(line) > 0 {
   fields := strings.fields(string(line[:]))
   if len(fields) == 0 { delete(fields); clear(&line); continue }
   assert(len(fields) >= 8)
   kind: analyzer.Kind
   switch fields[0] {
   case "level": kind = .Level
   case "spectrum": kind = .Spectrum
   case "spectrogram": kind = .Spectrogram
   case "note-spectrogram": kind = .Note_Spectrogram
   case "oscilloscope": kind = .Oscilloscope
   case "pitch": kind = .Pitch_Meter
   case "stereo": kind = .Stereo_Meter
   case: assert(false)
   }
   fresh := integer(fields[1]) != 0
   sr := number(fields[2]); n := integer(fields[3]); stride := int(number(fields[4])); window := number(fields[5]); base := int(number(fields[6])); cap := integer(fields[7])
   assert(n >= 0 && cap >= 0 && len(fields) == 8+2*n)
   left := make([]f32, n+2); right := make([]f32, n+2)
   left[0], left[n+1], right[0], right[n+1] = -12345, -12345, -12345, -12345
   for i in 0..<n { left[i+1] = number(fields[8+2*i]); right[i+1] = number(fields[9+2*i]) }
   old_l := make([]f32, n); old_r := make([]f32, n)
   copy(old_l, left[1:n+1]); copy(old_r, right[1:n+1])
   new_table := make([]f32, cap+2)
   new_table[0], new_table[cap+1] = -12345, -12345
   if !fresh && len(table) >= 2 { copy(new_table[1:cap+1], table[1:len(table)-1]) }
   delete(table); table = new_table
   old_table := make([]f32, cap+2)
   copy(old_table, table)
   config := analyzer.Config{kind = kind, sample_rate = sr, max_frames = n, base = base, stride = stride, window = window}
   if fresh { assert(analyzer.init(&state, config, &workspace)) } else {
    // Configuration is supplied on each protocol row; retain accumulated state.
    temp: analyzer.State
    assert(analyzer.init(&temp, config, &workspace))
    state.config = temp.config; state.coefficient = temp.coefficient
   }
   old_allocator, old_temp := context.allocator, context.temp_allocator
   blocked := old_allocator; blocked.procedure = nil
   context.allocator, context.temp_allocator = blocked, blocked
   slot := analyzer.status(&state).next_slot
   ok := analyzer.process(&state, left[1:n+1], right[1:n+1], table[1:cap+1])
   context.allocator, context.temp_allocator = old_allocator, old_temp
   assert(ok && left[0] == -12345 && left[n+1] == -12345 && right[0] == -12345 && right[n+1] == -12345 && table[0] == -12345 && table[cap+1] == -12345)
   for i in 0..<n { assert(transmute(u32)left[i+1] == transmute(u32)old_l[i] && transmute(u32)right[i+1] == transmute(u32)old_r[i]) }
   if kind == .Spectrogram || kind == .Note_Spectrogram {
    frame_width := 32 if kind == .Spectrogram else 12
    payload := 512 if kind == .Spectrogram else 96
    for i in 0..<cap {
     relative := i-base
     writable := relative >= slot*frame_width && relative < (slot+1)*frame_width || relative == payload
     if !writable { assert(transmute(u32)table[i+1] == transmute(u32)old_table[i+1]) }
    }
   }
   fmt.printf("%d", analyzer.status(&state).clamped)
   for v in table[1:cap+1] { fmt.printf(" %08x", transmute(u32)v) }
   fmt.println()
   delete(left); delete(right); delete(old_l); delete(old_r); delete(old_table)
   delete(fields)
   clear(&line)
  }
  if c < 0 { break }
 }
 delete(table); delete(line)
}
