package consumer

import "core:testing"
import delay ".."

snapshot :: proc(p: ^delay.Processor) -> [size_of(delay.Processor)]u8 {
 result: [size_of(delay.Processor)]u8
 bytes := cast([^]u8)p
 for i in 0..<len(result) { result[i] = bytes[i] }
 return result
}

@(test)
successful_reprepare_releases_old_workspace :: proc(t: ^testing.T) {
 old, fresh: [324]f32
 p: delay.Processor
 testing.expect(t, delay.prepare(&p, .Time_Align, 8000, old[:]))
 testing.expect(t, delay.set_signed_ms(&p, 10))
 left := [2]f32{1, 0}; right := [2]f32{0, 1}
 testing.expect(t, delay.process(&p, left[:], right[:]))
 saved := old
 testing.expect(t, delay.prepare(&p, .Time_Align, 8000, fresh[:]))
 value, ok := delay.get(&p, 1)
 testing.expect(t, ok && value == 0 && old == saved)
 left = {1, 0}; right = {0, 1}
 testing.expect(t, delay.process(&p, left[:], right[:]))
 testing.expect(t, left == [2]f32{1, 0} && right == [2]f32{0, 1} && old == saved)
}

@(test)
consumer_contract :: proc(t: ^testing.T) {
 nan := transmute(f32)(u32(0x7fc00000))
 inf := transmute(f32)(u32(0x7f800000))
 for k in 0..<4 {
  kind := delay.Kind(k)
  n, ok := delay.scratch_len(kind, 8000)
  testing.expect(t, ok)
  a_store, b_store, proposed: [32001]f32
  a_store[n], b_store[n], proposed[n] = 77, 77, 91
  a, b, unprepared: delay.Processor
  l := [4]f32{1, 2, 3, 4}; r := [4]f32{4, 3, 2, 1}
  testing.expect(t, !delay.process(&unprepared, l[:], r[:]))
  testing.expect(t, !delay.prepare(&unprepared, kind, 8000, a_store[:n-1]))
  testing.expect(t, delay.prepare(&a, kind, 8000, a_store[:n+1]))
  testing.expect(t, delay.prepare(&b, kind, 8000, b_store[:n]))
  testing.expect(t, a_store[n] == 77 && b_store[n] == 77)
  testing.expect(t, delay.process(&a, l[:], r[:]))
  l = {1,2,3,4}; r = {4,3,2,1}
  testing.expect(t, delay.process(&b, l[:], r[:]))
  saved := a_store
  proposed_before := proposed
  before := snapshot(&a)
  testing.expect(t, !delay.prepare(&a, kind, 8000, proposed[:n-1]))
  testing.expect(t, !delay.prepare(&a, kind, nan, proposed[:]))
  testing.expect(t, !delay.prepare(&a, kind, 7999, proposed[:]))
  testing.expect(t, !delay.prepare(&a, kind, 96001, proposed[:]))
  testing.expect(t, !delay.prepare(&a, delay.Kind(100), 8000, proposed[:]))
  testing.expect(t, !delay.prepare(&a, kind, 8000, a_store[:n]))
  testing.expect(t, proposed == proposed_before && a_store == saved && snapshot(&a) == before)
  d, _ := delay.describe(kind)
  testing.expect(t, !delay.set(&a, -1, 0) && !delay.set(&a, d.count, 0))
  testing.expect(t, !delay.set_named(&a, "missing", 0))
  for def, i in d.params[:d.count] {
   testing.expect(t, !delay.set(&a, i, nan) && !delay.set(&a, i, inf))
   testing.expect(t, !delay.set(&a, i, def.minimum-1) && !delay.set(&a, i, def.maximum+1))
  }
  testing.expect(t, !delay.set_signed_ms(&a, nan) && !delay.set_signed_ms(&a, 21))
  testing.expect(t, snapshot(&a) == before && a_store == saved)
  overlap := [5]f32{1,2,3,4,5}; overlap_before := overlap
  testing.expect(t, !delay.process(&a, overlap[:4], overlap[1:]) && overlap == overlap_before)
  testing.expect(t, !delay.process(&a, l[:3], r[:]))
  testing.expect(t, !delay.process(&a, a_store[:4], r[:]))
  for bad in ([2]f32{nan, inf}) {
   l = {1,2,3,4}; r = {4,3,2,bad}
   lb, rb := transmute([4]u32)l, transmute([4]u32)r
   testing.expect(t, !delay.process(&a, l[:], r[:]))
   testing.expect(t, transmute([4]u32)l == lb && transmute([4]u32)r == rb)
  }
  testing.expect(t, snapshot(&a) == before && a_store == saved)
  testing.expect(t, delay.process(&a, l[:0], r[:0]) && snapshot(&a) == before)
  l = {1,0,0,0}; r = {0,0,0,0}; x := l; y := r
  testing.expect(t, delay.process(&a, l[:], r[:]) && delay.process(&b, x[:], y[:]))
  testing.expect(t, l == x && r == y && a_store == b_store)
  for bypass in ([2]bool{false, true}) {
   testing.expect(t, delay.set_bypass(&a, bypass))
   old, old_temp := context.allocator, context.temp_allocator
   trap := old; trap.procedure = nil
   context.allocator, context.temp_allocator = trap, trap
   processed := delay.process(&a, l[:], r[:])
   context.allocator, context.temp_allocator = old, old_temp
   testing.expect(t, processed)
  }
 }
}

@(test)
odd_split_and_rejected_workspace_preserved :: proc(t: ^testing.T) {
 nan := transmute(f32)(u32(0x7fc00000))
 neg_zero := transmute(f32)(u32(0x80000000))
 for k in 0..<4 {
  kind := delay.Kind(k)
  rate: f32
  n: int
  for step in 0..<400 {
   rate = 8000 + f32(step)*0.25
   size, ok := delay.scratch_len(kind, rate)
   testing.expect(t, ok)
   if size%2 == 1 { n = size; break }
  }
  testing.expect(t, n > 0)
  store := make([]f32, n+2); defer delete(store)
  for &x, i in store { x = f32(i) + 0.5 }
  p: delay.Processor
  testing.expect(t, delay.prepare(&p, kind, rate, store[1:n+1]))
  testing.expect(t, store[0] == 0.5 && store[n+1] == f32(n+1)+0.5)
  l := [3]f32{1, 0, -1}; r := [3]f32{0, 1, 0}
  testing.expect(t, delay.process(&p, l[:], r[:]))
  // Each rejection must leave the offered storage and the processor untouched.
  offered := make([]f32, n+1); defer delete(offered)
  for &x, i in offered { x = f32(i)*3 + 1 }
  offered_before := make([]f32, n+1); defer delete(offered_before)
  copy(offered_before, offered)
  before := snapshot(&p)
  rejected := true
  for bad in ([?]f32{0, -8000, 7999.99, 96000.5, neg_zero, nan}) {
   rejected &&= !delay.prepare(&p, kind, bad, offered)
  }
  testing.expect(t, rejected)
  testing.expect(t, !delay.prepare(&p, kind, rate, offered[:n-1]))
  testing.expect(t, !delay.prepare(&p, kind, rate, offered[:0]))
  testing.expect(t, !delay.prepare(&p, kind, rate, nil))
  testing.expect(t, !delay.prepare(nil, kind, rate, offered))
  testing.expect(t, !delay.prepare(&p, kind, rate, store[1:n+1]))
  testing.expect(t, !delay.prepare(&p, kind, rate, store[0:n]))
  testing.expect(t, snapshot(&p) == before)
  for x, i in offered { testing.expect(t, x == offered_before[i]) }
  testing.expect(t, store[0] == 0.5 && store[n+1] == f32(n+1)+0.5)
 }
}

Holder :: struct { pad: [1200]f32, proc_state: delay.Processor }

@(test)
processor_storage_overlap_rejected :: proc(t: ^testing.T) {
 holder: Holder
 for &x, i in holder.pad { x = f32(i) }
 n, ok := delay.scratch_len(.Time_Align, 8000)
 testing.expect(t, ok)
 // Offer a workspace whose tail covers the processor object itself.
 base := cast([^]f32)&holder.pad[len(holder.pad)-10]
 testing.expect(t, !delay.prepare(&holder.proc_state, .Time_Align, 8000, base[:n]))
 testing.expect(t, snapshot(&holder.proc_state) == [size_of(delay.Processor)]u8{})
 clean: [324]f32
 testing.expect(t, delay.prepare(&holder.proc_state, .Time_Align, 8000, clean[:]))
 before := snapshot(&holder.proc_state)
 testing.expect(t, !delay.prepare(&holder.proc_state, .Time_Align, 8000, base[:n]))
 // Audio buffers overlapping the processor are rejected without mutation.
 alias := cast([^]f32)&holder.proc_state
 right: [4]f32 = {1, 2, 3, 4}
 testing.expect(t, !delay.process(&holder.proc_state, alias[:4], right[:]))
 testing.expect(t, !delay.process(&holder.proc_state, right[:], alias[:4]))
 testing.expect(t, snapshot(&holder.proc_state) == before && right == [4]f32{1, 2, 3, 4})
 for x, i in holder.pad[:len(holder.pad)-10] { testing.expect(t, x == f32(i)) }
}
