package consumer

import "core:testing"
import "core:mem"

import fx ".."

@(test)
public_catalog_and_defaults :: proc(t: ^testing.T) {
 expected := [?]fx.Description{
  {"gain", {{"gain", 0, -60, 24, "dB"}, {}}, 1, -1},
  {"mute", {{"on", 1, 0, 1, ""}, {}}, 1, -1},
  {"polarity", {{"flip-l", 1, 0, 1, ""}, {"flip-r", 1, 0, 1, ""}}, 2, -1},
  {"dc-offset", {{"freq", 10, 1, 200, "Hz"}, {}}, 1, -1},
  {"dry-wet", {{"mix", 1, 0, 1, ""}, {"gain", 0, -24, 24, "dB"}}, 2, 0},
  {"section", {{"on", 1, 0, 1, ""}, {"count", 64, 0, 256, ""}}, 2, -1},
  {"channel-divider", {{"mode", 0, 0, 3, ""}, {}}, 1, -1},
  {"fir-crossover", {{"freq", 1000, 20, 20000, "Hz"}, {"band", 0, 0, 1, ""}}, 2, -1},
 }
 for want, i in expected {
  kind, found := fx.kind_by_name(want.name); testing.expect(t, found && kind == fx.Kind(i))
  got, ok := fx.describe(kind); testing.expect(t, ok && got == want)
  e: fx.Effect; testing.expect(t, fx.init(&e, kind))
  for j in 0..<want.count {
   p := want.params[j]
   value, valid := fx.get(&e, j); testing.expect(t, valid && value == p.default_value)
   testing.expect(t, fx.set_named(&e, p.name, p.maximum))
   value, valid = fx.get(&e, j); testing.expect(t, valid && value == p.maximum)
  }
  _, valid := fx.get(&e, want.count); testing.expect(t, !valid)
 }
}

@(test)
public_processing :: proc(t: ^testing.T) {
 // Golden first samples at 48 kHz, with default controls.
 left_want := [?]f32{1, 0, -1, 0.99869186, 1, 1, 1, 0.00001534}
 right_want := [?]f32{-0.5, 0, 0.5, -0.49934593, -0.5, -0.5, -0.5, -0.00000767}
 for i in 0..<8 {
  e: fx.Effect; testing.expect(t, fx.init(&e, fx.Kind(i)))
  l := [2]f32{1, 0}; r := [2]f32{-0.5, 0}
  testing.expect(t, fx.process(&e, {48000}, l[:1], r[:1]))
  testing.expect(t, abs(l[0]-left_want[i]) < 0.00001 && abs(r[0]-right_want[i]) < 0.00001)
  testing.expect(t, fx.process(&e, {48000}, l[1:], r[1:]))
  tail_l, tail_r := l[1], r[1]
  testing.expect(t, fx.reset(&e))
  l = {1, 0}; r = {-0.5, 0}
  testing.expect(t, fx.process(&e, {48000}, l[:], r[:]))
  testing.expect(t, l[1] == tail_l && r[1] == tail_r)
 }
}

@(test)
routing_wet_and_overlap :: proc(t: ^testing.T) {
 e: fx.Effect; testing.expect(t, fx.init(&e, .Channel_Divider))
 for mode in 0..<4 {
  testing.expect(t, fx.set(&e, 0, f32(mode)))
  l := [1]f32{1}; r := [1]f32{2}
  testing.expect(t, fx.process(&e, {48000}, l[:], r[:]))
  wl := [4]f32{1, 1, 2, 2}; wr := [4]f32{2, 1, 2, 1}
  testing.expect(t, l[0] == wl[mode] && r[0] == wr[mode])
 }
 thresholds := [?]f32{0.5, 1.5, 2.5}
 for threshold, i in thresholds {
  for side in 0..<2 {
   bits := transmute(u32)threshold - u32(1-side)
   testing.expect(t, fx.set(&e, 0, transmute(f32)bits))
   l := [1]f32{1}; r := [1]f32{2}
   testing.expect(t, fx.process(&e, {48000}, l[:], r[:]))
   wl := [4]f32{1, 1, 2, 2}; wr := [4]f32{2, 1, 2, 1}
   testing.expect(t, l[0] == wl[i+side] && r[0] == wr[i+side])
  }
 }
 testing.expect(t, fx.init(&e, .Gain)); testing.expect(t, fx.set(&e, 0, 6))
 gl := [1]f32{1}; gr := [1]f32{-1}
 testing.expect(t, fx.process(&e, {48000}, gl[:], gr[:]))
 testing.expect(t, abs(gl[0]-1.9952623) < 0.00001 && abs(gr[0]+1.9952623) < 0.00001)
 testing.expect(t, fx.init(&e, .Dry_Wet)); testing.expect(t, fx.set(&e, 0, 0))
 testing.expect(t, fx.set(&e, 1, 6))
 l := [1]f32{1}; r := [1]f32{-1}
 testing.expect(t, fx.process(&e, {48000}, l[:], r[:]))
 testing.expect(t, abs(l[0]-1.9952623) < 0.00001 && abs(r[0]+1.9952623) < 0.00001)
 samples := [3]f32{1, -0.0, 2}; before := samples
 testing.expect(t, !fx.process(&e, {48000}, samples[:2], samples[1:]))
 testing.expect(t, transmute([3]u32)samples == transmute([3]u32)before)
 testing.expect(t, !fx.process(&e, {0}, samples[:1], samples[2:]))
 testing.expect(t, transmute([3]u32)samples == transmute([3]u32)before)
 testing.expect(t, fx.process(&e, {48000}, samples[:1], samples[2:]))
}

// Counts every allocator operation, including unsuccessful allocation attempts.
Alloc_Counter :: struct { calls: u64 }
count_allocations :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
 c := (^Alloc_Counter)(data)
 c.calls += 1
 return nil, .Out_Of_Memory
}

@(test)
public_allocation_and_isolation :: proc(t: ^testing.T) {
 permanent, temporary: Alloc_Counter
 ok := true
 {
  context.allocator = mem.Allocator{procedure = count_allocations, data = &permanent}
  context.temp_allocator = mem.Allocator{procedure = count_allocations, data = &temporary}
  for i in 0..<8 {
   a, b, reference: fx.Effect
   kind := fx.Kind(i)
   ok = fx.init(&a, kind) && fx.init(&b, kind) && fx.init(&reference, kind) && ok
   d, valid := fx.describe(kind); ok = valid && ok
   for j in 0..<d.count {
    ok = fx.set(&a, j, d.params[j].default_value) && fx.set_named(&b, d.params[j].name, d.params[j].default_value) && ok
   }
   ok = !fx.set(&a, d.count, 0) && !fx.set_named(&a, "missing", 0) && ok
   // Guards and the longer channel's tail must remain untouched.
   l := [5]f32{91, 1, 0.25, 77, 92}; r := [4]f32{81, -0.5, 0.5, 82}
   ok = fx.process(&a, {48000}, l[1:4], r[1:3]) && ok
   ok = l[0] == 91 && l[3] == 77 && l[4] == 92 && r[0] == 81 && r[3] == 82 && ok
   bl := [2]f32{1, 0.25}; br := [2]f32{-0.5, 0.5}
   rl, rr := bl, br
   ok = fx.process(&b, {48000}, bl[:], br[:]) && fx.process(&reference, {48000}, rl[:], rr[:]) && ok
   ok = bl == rl && br == rr && ok
   al := [1]f32{0.75}; ar := [1]f32{-0.25}
   ok = fx.process(&a, {48000}, al[:], ar[:]) && ok
   bl = {0.3, -0.2}; br = {-0.4, 0.1}; rl, rr = bl, br
   ok = fx.process(&b, {48000}, bl[:], br[:]) && fx.process(&reference, {48000}, rl[:], rr[:]) && bl == rl && br == rr && ok
   bad := [2]f32{transmute(f32)u32(0x7fc00000), 1}; other := [2]f32{1, 2}
   before, before_other := bad, other
   ok = !fx.process(&a, {48000}, bad[:], other[:]) && ok
   ok = transmute([2]u32)bad == transmute([2]u32)before && other == before_other && ok
   ok = !fx.process(&a, {0}, bl[:], br[:]) && !fx.process(&a, {48000}, bl[:], bl[:]) && ok
   ok = fx.reset(&a) && fx.reset(&b) && fx.reset(&reference) && ok
   bl = {1, 0.25}; br = {-0.5, 0.5}; rl, rr = bl, br
   ok = fx.process(&b, {48000}, bl[:], br[:]) && fx.process(&reference, {48000}, rl[:], rr[:]) && bl == rl && br == rr && ok
  }
 }
 testing.expect(t, ok)
 testing.expect(t, permanent.calls == 0 && temporary.calls == 0, "FX called a context allocator")
}

@(test)
allocation_counter_positive_control :: proc(t: ^testing.T) {
 permanent, temporary: Alloc_Counter
 {
  context.allocator = mem.Allocator{procedure = count_allocations, data = &permanent}
  context.temp_allocator = mem.Allocator{procedure = count_allocations, data = &temporary}
  _, _ = make([]byte, 8)
  _, _ = make([]byte, 8, context.temp_allocator)
 }
 testing.expect(t, permanent.calls > 0 && temporary.calls > 0)
}

@(test)
denial_preserves_processing_history :: proc(t: ^testing.T) {
 for kind in 0..<8 {
  effect: fx.Effect
  testing.expect(t, fx.init(&effect, fx.Kind(kind)))
  left := [2]f32{1, 0.25}; right := [2]f32{-0.5, 0.75}
  testing.expect(t, fx.process(&effect, {48000}, left[:], right[:]))
  reference := effect
  bad := [2]f32{0.5, transmute(f32)u32(0x7fc00000)}
  other := [2]f32{0.2, 0.3}
  before, before_other := bad, other
  testing.expect(t, !fx.process(&effect, {48000}, bad[:], other[:]))
  testing.expect(t, transmute([2]u32)bad == transmute([2]u32)before && other == before_other)
  testing.expect(t, !fx.process(&effect, {0}, left[:], right[:]))
  bad_values := [?]u32{0x7fc00000, 0x7f800000, 0xff800000}
  for bits in bad_values {
   x := [2]f32{0.5, 0.25}; y := [2]f32{0.2, transmute(f32)bits}
   old_x, old_y := x, y
   testing.expect(t, !fx.process(&effect, {48000}, x[:], y[:]))
   testing.expect(t, transmute([2]u32)x == transmute([2]u32)old_x && transmute([2]u32)y == transmute([2]u32)old_y)
   copy := effect
   testing.expect(t, fx.set(&copy, 0, transmute(f32)bits))
   description, _ := fx.describe(fx.Kind(kind))
   value, _ := fx.get(&copy, 0)
   want := description.params[0].default_value
   if bits == 0x7f800000 { want = description.params[0].maximum }
   if bits == 0xff800000 { want = description.params[0].minimum }
   testing.expect(t, value == want)
  }
  testing.expect(t, !fx.init(&effect, fx.Kind(999)))
  a := [2]f32{0.1, -0.3}; b := [2]f32{-0.2, 0.4}
  c, d := a, b
  testing.expect(t, fx.process(&effect, {48000}, a[:], b[:]))
  testing.expect(t, fx.process(&reference, {48000}, c[:], d[:]))
  testing.expect(t, a == c && b == d)
 }
}

@(test)
mixed_kind_history_isolation :: proc(t: ^testing.T) {
 effects, references: [8]fx.Effect
 for i in 0..<8 {
  testing.expect(t, fx.init(&effects[i], fx.Kind(i)))
  testing.expect(t, fx.init(&references[i], fx.Kind(i)))
 }
 expected_l, expected_r: [8][16][2]f32
 for k in 0..<8 {
  for step in 0..<16 {
   l := [2]f32{f32(step+1)/17, f32(k-4)/8}
   r := [2]f32{f32(k+1)/13, -f32(step+1)/19}
   testing.expect(t, fx.process(&references[k], {48000}, l[:], r[:]))
   expected_l[k][step], expected_r[k][step] = l, r
  }
 }
 for step in 0..<16 {
  for i in 0..<8 {
   k := (i * 3 + step) % 8
   l := [2]f32{f32(step+1)/17, f32(k-4)/8}
   r := [2]f32{f32(k+1)/13, -f32(step+1)/19}
   testing.expect(t, fx.process(&effects[k], {48000}, l[:], r[:]))
   testing.expect(t, l == expected_l[k][step] && r == expected_r[k][step])
  }
 }
}
