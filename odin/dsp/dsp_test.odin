package dsp

import "core:testing"
import "core:math"
import "core:mem"


@(test)
nil_delay_line_is_safe :: proc(t: ^testing.T) {
 mem := [2]f32{17, 29}
 before := mem
 write(nil, mem[:], 3)
 testing.expect_value(t, tap(nil, mem[:], 1), 0)
 testing.expect_value(t, read(nil, mem[:], 1.5), 0)
 testing.expect_value(t, allpass(nil, mem[:], 1, 1, 0.5), 0)
 testing.expect(t, mem == before)
}

@(test)
zero_gain_and_invalid_descriptor :: proc(t: ^testing.T) {
 mem := [4]f32{71, 0, 0, 72}
 cursor := 1
 line := carve(&cursor, 3, 2)
 inputs := [4]f32{3, 5, 7, 9}
 for x, i in inputs {
  expected := [4]f32{0, 0, 3, 5}
  testing.expect_value(t, allpass(&line, mem[:], x, 2, 0), expected[i])
 }
 before := mem
 invalid := Delay_Line{offset = 3, length = 2, position = 0}
 write(&invalid, mem[:], 42)
 testing.expect_value(t, tap(&invalid, mem[:], 1), 0)
 testing.expect_value(t, read(&invalid, mem[:], 1.5), 0)
 testing.expect_value(t, allpass(&invalid, mem[:], 1, 1, 0), 0)
 testing.expect(t, mem == before && invalid.position == 0 && mem[0] == 71 && mem[3] == 72)
}

@(test)
fractional_reads_across_wrap :: proc(t: ^testing.T) {
 mem := [5]f32{91, 0, 0, 0, 92}
 cursor := 1
 line := carve(&cursor, 4, 3)
 inputs := [5]f32{2, 4, 6, 8, 10}
 for x in inputs { write(&line, mem[:], x) }
 // Chronological history after wrapping is 6, 8, 10.
 testing.expect_value(t, read(&line, mem[:], 1.25), f32(9.5))
 testing.expect_value(t, read(&line, mem[:], 2.5), f32(7))
 testing.expect_value(t, read(&line, mem[:], 3.5), f32(6))
 testing.expect(t, mem[0] == 91 && mem[4] == 92)
}

@(test)
views :: proc(t: ^testing.T) {
 data := [5]f32{1, 2, 3, 4, 5}
 v := sample_view(data[:], 2, 48000)
 testing.expect_value(t, frames(v), 2)
 testing.expect_value(t, channels(v), 2)
 testing.expect_value(t, sample_rate(v), 48000)
 x, ok := sample_at(v, 1, 1)
 testing.expect(t, ok && x == 4)
 _, ok = sample_at(v, 2, 0)
 testing.expect(t, !ok)
 testing.expect_value(t, frames(sample_view(data[:], 0, 0)), 0)
 _, ok = sample(Sample_Source{}, 0)
 testing.expect(t, !ok)
}
@(test)
delays :: proc(t: ^testing.T) {
 mem := [6]f32{0, 0, 0, 0, 0, 99}
 cursor := 0
 a := carve(&cursor, 5, 2)
 b := carve(&cursor, 5, 3)
 testing.expect(t, cursor == 5 && capacity(a) == 2 && capacity(b) == 3)
 for i in 1..=12 {
  write(&a, mem[:], f32(i))
  write(&b, mem[:], f32(-i))
  testing.expect(t, tap(&a, mem[:], 1) == f32(i))
  testing.expect(t, tap(&b, mem[:], 1) == f32(-i))
 }
 testing.expect(t, mem[5] == 99 && read(&b, mem[:], 1.5) == -11.5)
 old := b.position
 before := mem
 write(&b, mem[:4], 42)
 testing.expect(t, b.position == old && mem == before)
 testing.expect(t, allpass(&b, mem[:4], 1, 1, 0.5) == 0 && b.position == old && mem == before)
 b.position = 3
 write(&b, mem[:], 1)
 testing.expect(t, b.position == 3 && mem == before)
}
@(test)
numeric :: proc(t: ^testing.T) {
 mem := [2]f32{0, 0}
 cursor := 0
 l := carve(&cursor, 2, 2)
 maxf := f32(3.4028234663852886e38)
 testing.expect(t, allpass(&l, mem[:], maxf, 1, 2) == 0 && l.position == 0 && mem[0] == 0)
 write(&l, mem[:], maxf)
 write(&l, mem[:], -maxf)
 testing.expect(t, read(&l, mem[:], 1) == -maxf)
 testing.expect(t, read(&l, mem[:], maxf) == maxf)
 write(&l, mem[:], math.inf_f32(1))
 testing.expect(t, tap(&l, mem[:], 1) == 0)
}

@(test)
allpass_impulse_and_exhaustion :: proc(t: ^testing.T) {
 // Independently calculated impulse response for a two-sample delay, gain 1/2.
 mem := [3]f32{0, 0, 73}
 cursor := 0
 line := carve(&cursor, 2, 8)
 empty := carve(&cursor, 2, 1)
 testing.expect(t, capacity(line) == 2 && capacity(empty) == 0 && cursor == 2)
 expected := [6]f32{-0.5, 0, 0.75, 0, 0.375, 0}
 for want, i in expected {
  x: f32 = 0
  if i == 0 { x = 1 }
  testing.expect_value(t, allpass(&line, mem[:], x, 2, 0.5), want)
 }
 before := mem
 write(&empty, mem[:], 9)
 testing.expect(t, mem == before && mem[2] == 73)
 testing.expect_value(t, tap(&empty, mem[:], 1), 0)
}

@(test)
invalid_frame_indices :: proc(t: ^testing.T) {
 data := [3]f32{1, 2, 99}
 v := sample_view(data[:], 2, 44100)
 _, neg_frame := sample_at(v, -1, 0)
 _, neg_channel := sample_at(v, 0, -1)
 _, channel_end := sample_at(v, 0, 2)
 _, partial := sample_at(v, 1, 0)
 testing.expect(t, !neg_frame && !neg_channel && !channel_end && !partial)
}

provider_lookup :: proc(ctx: rawptr, id: u32) -> (Sample_View, bool) {
 data := cast(^[2]f32)ctx
 if id != 7 { return {}, false }
 return sample_view(data[:], 1, 22050), true
}

failed_provider_lookup :: proc(ctx: rawptr, id: u32) -> (Sample_View, bool) {
 data := cast(^[1]f32)ctx
 return sample_view(data[:], 1, 48000), false
}

@(test)
failed_provider_does_not_expose_view :: proc(t: ^testing.T) {
 data := [1]f32{42}
 view, found := sample(Sample_Source{ctx = &data, lookup = failed_provider_lookup}, 0)
 _, accessible := sample_at(view, 0, 0)
 testing.expect(t, !found && !accessible && frames(view) == 0)
}

@(test)
provider_and_nonfinite_failures :: proc(t: ^testing.T) {
 data := [2]f32{3, 4}
 source := Sample_Source{ctx = &data, lookup = provider_lookup}
 view, found := sample(source, 7)
 value, valid := sample_at(view, 1, 0)
 testing.expect(t, found && valid && value == 4 && sample_rate(view) == 22050)
 _, found = sample(source, 8)
 testing.expect(t, !found)
 mem := [2]f32{5, 6}
 cursor := 0
 line := carve(&cursor, 2, 2)
 before := mem
 testing.expect_value(t, allpass(&line, mem[:], math.inf_f32(1), 1, 0.5), 0)
 testing.expect_value(t, allpass(&line, mem[:], 1, 1, math.nan_f32()), 0)
 testing.expect(t, mem == before && line.position == 0)
}

@(test)
carve_boundaries_and_stale_source :: proc(t: ^testing.T) {
 cursor := 1
 original := cursor
 line := carve(&cursor, 4, -1)
 testing.expect(t, cursor == original && capacity(line) == 0)
 line = carve(nil, 4, 1)
 testing.expect_value(t, capacity(line), 0)
 cursor = 10
 line = carve(&cursor, 4, 2)
 testing.expect(t, cursor == 4 && capacity(line) == 0)
 if size_of(int) == 8 {
  cursor = int(u64(1) << 32)
  line = carve(&cursor, cursor+3, 3)
  testing.expect(t, line.offset == int(u64(1) << 32) && capacity(line) == 3)
 }
 data := [256]f32{}
 v := sample_view(data[:], 255, 1)
 testing.expect_value(t, frames(v), 1)
 _, ok := sample_at(v, 1, 0)
 testing.expect(t, !ok)
}

@(test)
single_slot_and_clamped_taps :: proc(t: ^testing.T) {
 mem := [3]f32{11, 0, 22}
 cursor := 1
 line := carve(&cursor, 2, 1)
 for i in 0..<20 {
  write(&line, mem[:], f32(i))
  testing.expect(t, line.position == 0 && tap(&line, mem[:], 0) == f32(i))
  testing.expect(t, tap(&line, mem[:], max(int)) == f32(i))
  testing.expect(t, read(&line, mem[:], math.nan_f32()) == f32(i))
 }
 testing.expect(t, mem[0] == 11 && mem[2] == 22)
}

@(test)
partial_arena_rejects_in_bounds_slot :: proc(t: ^testing.T) {
 // The head slot exists, but the complete carved region does not.
 mem := [6]f32{10, 11, 12, 13, 14, 15}
 cursor := 2
 line := carve(&cursor, 5, 3)
 write(&line, mem[:], 21)
 before := mem
 old_position := line.position
 testing.expect(t, line.offset == 2 && old_position == 1)
 write(&line, mem[:4], 42)
 testing.expect(t, line.position == old_position && mem == before)
 testing.expect_value(t, tap(&line, mem[:4], 1), 0)
 testing.expect_value(t, allpass(&line, mem[:4], 1, 1, 0.5), 0)
 testing.expect(t, line.position == old_position && mem == before)
}

@(test)
overflowing_interpolation_and_allpass_preserve_state :: proc(t: ^testing.T) {
 maxf := f32(3.4028234663852886e38)
 mem := [2]f32{maxf, -maxf}
 cursor := 0
 line := carve(&cursor, 2, 2)
 before := mem
 testing.expect_value(t, read(&line, mem[:], 1.5), 0)
 testing.expect_value(t, allpass(&line, mem[:], maxf, 2, 1), 0)
 testing.expect(t, mem == before && line.position == 0)
}

@(test)
frame_index_extremes_are_rejected :: proc(t: ^testing.T) {
 data := [2]f32{12, 34}
 view := sample_view(data[:], 2, 48000)
 _, frame_ok := sample_at(view, max(int), 0)
 _, channel_ok := sample_at(view, 0, max(int))
 testing.expect(t, !frame_ok && !channel_ok && data == [2]f32{12, 34})
}

@(test)
hot_path_makes_no_allocations :: proc(t: ^testing.T) {
 tracker: mem.Tracking_Allocator
 mem.tracking_allocator_init(&tracker, context.allocator)
 defer mem.tracking_allocator_destroy(&tracker)
 {
  context.allocator = mem.tracking_allocator(&tracker)
  data := [4]f32{1, 2, 3, 4}
  view := sample_view(data[:], 2, 48000)
  _, _ = sample_at(view, 1, 1)
  cursor := 0
  line := carve(&cursor, len(data), 3)
  for i in 0..<20 {
   write(&line, data[:], f32(i))
   _ = tap(&line, data[:], 1)
   _ = read(&line, data[:], 1.5)
   _ = allpass(&line, data[:], 1, 2, 0.5)
  }
 }
 testing.expect_value(t, tracker.total_allocation_count, 0)
}

@(test)
nonfinite_fractional_delays_use_latest_sample :: proc(t: ^testing.T) {
 data := [3]f32{3, 5, 7}
 cursor := 0
 line := carve(&cursor, len(data), 3)
 write(&line, data[:], 11)
 before := data
 position := line.position
 testing.expect_value(t, read(&line, data[:], math.inf_f32(1)), 11)
 testing.expect_value(t, read(&line, data[:], math.inf_f32(-1)), 11)
 testing.expect(t, data == before && line.position == position)
}
