// raven-ir extract-quint (raven-ir/1 quint)
// GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-quint`.
// source: odin/rt/core
// source-file: decisions.odin sha256=692adf7072914bb4d0774f2e0fe3967a746801a36229853b9bfb0347a2a8ef55
// overflow-default: wrap
// body-sha256: eb6dbd3a1963bf46461e808d3678be0fbdd76ae0ad29532b8944cbbae1f6b36b
module rt_core {
  // ---- fixed-width integer primitives (Quint `int` is unbounded) ----
  pure def wrap_modulo(x: int, modulus: int): int = if (x % modulus < 0) x % modulus + modulus else x % modulus
  pure def wrap_u8(x: int): int = wrap_modulo(x, 256)
  pure def in_u32(x: int): bool = x >= 0 and x <= 4294967295
  pure def in_u64(x: int): bool = x >= 0 and x <= 18446744073709551615
  pure def wrap_u64(x: int): int = wrap_modulo(x, 18446744073709551616)
  pure def div_trunc(a: int, b: int): int = if (b == 0) 0 else a / b
  pure def rem_trunc(a: int, b: int): int = if (b == 0) 0 else a % b
  pure def floor_div(a: int, b: int): int = if (a >= 0) a / b else -((-a + b - 1) / b)
  pure def shift_amount(n: int): int = if (n < 0 or n > 127) 0 else n
  pure def shl_raw(a: int, n: int): int = a * 2^shift_amount(n)
  pure def shr_raw(a: int, n: int): int = floor_div(a, 2^shift_amount(n))
  pure def bit_at(v: int, i: int): int = (v / 2^i) % 2
  pure def bit_op(op: int, x: int, y: int): int = if (op == 0) x * y else if (op == 1) x + y - x * y else if (op == 2) (x + y) % 2 else x * (1 - y)
  pure def bit_combine(op: int, a: int, b: int, bits: int): int = {
    val ua = wrap_modulo(a, 2^bits)
    val ub = wrap_modulo(b, 2^bits)
    0.to(bits - 1).fold(0, (acc, i) => acc + bit_op(op, bit_at(ua, i), bit_at(ub, i)) * 2^i)
  }
  
  pure val U64_MAX = 18446744073709551615
  pure val MAX_RING_CAPACITY = 4611686018427387904
  pure val NOTE_CHANNELS = 16
  pure val NOTE_KEYS = 128
  pure val RUN_REBASE_LIMIT = 1099511627776
  
  // decisions.odin:34:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def sat_add(a: int, b: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t1 = (U64_MAX - a)
    val e2 = not(in_u64(t1))
    val f3 = if (e2) { ...f0, done: true, fault: true } else if ((b > t1)) {
      val f4 = { ...f0, ret: U64_MAX, done: true }
      f4
    } else {
      f0
    }
    val f5 = if (f3.done) f3 else {
      val t7 = (a + b)
      val e8 = not(in_u64(t7))
      val f6 = if (e8) { ...f3, done: true, fault: true } else { ...f3, ret: t7, done: true }
      f6
    }
    { ret: f5.ret, fault: f5.fault }
  }
  
  // decisions.odin:42:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def sat_incr_u32(n: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val f1 = if ((n == 4294967295)) {
      val f2 = { ...f0, ret: n, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val t5 = (n + 1)
      val e6 = not(in_u32(t5))
      val f4 = if (e6) { ...f1, done: true, fault: true } else { ...f1, ret: t5, done: true }
      f4
    }
    { ret: f3.ret, fault: f3.fault }
  }
  
  // decisions.odin:52:1
  pure def ring_capacity_request_ok(min_capacity: int): { ret: bool, fault: bool } = {
    val f0 = { done: false, fault: false, ret: false }
    val f1 = { ...f0, ret: (min_capacity <= MAX_RING_CAPACITY), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // decisions.odin:60:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def ring_capacity_for(min_capacity: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0, l1_x: 0 }
    val f1 = if ((min_capacity <= 1)) {
      val f2 = { ...f0, ret: 1, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val t4 = (min_capacity - 1)
      val e5 = not(in_u64(t4))
      val f6 = if (e5) { ...f1, done: true, fault: true } else { ...f1, l1_x: t4 }
      f6
    }
    val f7 = if (f3.done) f3 else {
      val e8 = (1 < 0 or 1 >= 64)
      val f9 = if (e8) { ...f3, done: true, fault: true } else { ...f3, l1_x: wrap_u64(bit_combine(1, f3.l1_x, shr_raw(f3.l1_x, 1), 64)) }
      f9
    }
    val f10 = if (f7.done) f7 else {
      val e11 = (2 < 0 or 2 >= 64)
      val f12 = if (e11) { ...f7, done: true, fault: true } else { ...f7, l1_x: wrap_u64(bit_combine(1, f7.l1_x, shr_raw(f7.l1_x, 2), 64)) }
      f12
    }
    val f13 = if (f10.done) f10 else {
      val e14 = (4 < 0 or 4 >= 64)
      val f15 = if (e14) { ...f10, done: true, fault: true } else { ...f10, l1_x: wrap_u64(bit_combine(1, f10.l1_x, shr_raw(f10.l1_x, 4), 64)) }
      f15
    }
    val f16 = if (f13.done) f13 else {
      val e17 = (8 < 0 or 8 >= 64)
      val f18 = if (e17) { ...f13, done: true, fault: true } else { ...f13, l1_x: wrap_u64(bit_combine(1, f13.l1_x, shr_raw(f13.l1_x, 8), 64)) }
      f18
    }
    val f19 = if (f16.done) f16 else {
      val e20 = (16 < 0 or 16 >= 64)
      val f21 = if (e20) { ...f16, done: true, fault: true } else { ...f16, l1_x: wrap_u64(bit_combine(1, f16.l1_x, shr_raw(f16.l1_x, 16), 64)) }
      f21
    }
    val f22 = if (f19.done) f19 else {
      val e23 = (32 < 0 or 32 >= 64)
      val f24 = if (e23) { ...f19, done: true, fault: true } else { ...f19, l1_x: wrap_u64(bit_combine(1, f19.l1_x, shr_raw(f19.l1_x, 32), 64)) }
      f24
    }
    val f25 = if (f22.done) f22 else {
      val t27 = (f22.l1_x + 1)
      val e28 = not(in_u64(t27))
      val f26 = if (e28) { ...f22, done: true, fault: true } else { ...f22, ret: t27, done: true }
      f26
    }
    { ret: f25.ret, fault: f25.fault }
  }
  
  // decisions.odin:76:1
  pure def ring_len(write: int, read: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t2 = (write - read)
    val f1 = { ...f0, ret: wrap_u64(t2), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // decisions.odin:82:1
  pure def ring_advance(pos: int, n: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t2 = (pos + n)
    val f1 = { ...f0, ret: wrap_u64(t2), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // decisions.odin:87:1
  pure def ring_slot(pos: int, mask: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val f1 = { ...f0, ret: wrap_u64(bit_combine(0, pos, mask, 64)), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // decisions.odin:91:1
  pure def ring_is_empty(write: int, read: int): { ret: bool, fault: bool } = {
    val f0 = { done: false, fault: false, ret: false }
    val f1 = { ...f0, ret: (write == read), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // decisions.odin:95:1
  pure def ring_is_full(capacity: int, write: int, read: int): { ret: bool, fault: bool } = {
    val f0 = { done: false, fault: false, ret: false }
    val t2 = ring_len(write, read)
    val f1 = if (t2.fault) { ...f0, done: true, fault: true } else { ...f0, ret: (t2.ret == capacity), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // decisions.odin:102:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def ring_free_space(capacity: int, write: int, read: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t2 = ring_len(write, read)
    val t3 = (capacity - t2.ret)
    val e4 = t2.fault or not(in_u64(t3))
    val f1 = if (e4) { ...f0, done: true, fault: true } else { ...f0, ret: t3, done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // decisions.odin:107:1
  pure def ring_transfer_count(wanted: int, available: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val f1 = if ((wanted < available)) {
      val f2 = { ...f0, ret: wanted, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = { ...f1, ret: available, done: true }
      f4
    }
    { ret: f3.ret, fault: f3.fault }
  }
  
  // decisions.odin:116:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def ring_first_chunk(count: int, capacity: int, start: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0, l3_room: 0 }
    val t1 = (capacity - start)
    val e2 = not(in_u64(t1))
    val f3 = if (e2) { ...f0, done: true, fault: true } else { ...f0, l3_room: t1 }
    val f4 = if (f3.done) f3 else {
      val f5 = if ((count < f3.l3_room)) {
        val f6 = { ...f3, ret: count, done: true }
        f6
      } else {
        f3
      }
      f5
    }
    val f7 = if (f4.done) f4 else {
      val f8 = { ...f4, ret: f4.l3_room, done: true }
      f8
    }
    { ret: f7.ret, fault: f7.fault }
  }
  
  // decisions.odin:127:1
  pure def block_end(playhead: int, frames: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t2 = sat_add(playhead, frames)
    val f1 = if (t2.fault) { ...f0, done: true, fault: true } else { ...f0, ret: t2.ret, done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // decisions.odin:133:1
  pure def event_due(sample: int, end: int): { ret: bool, fault: bool } = {
    val f0 = { done: false, fault: false, ret: false }
    val f1 = { ...f0, ret: (sample < end), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // decisions.odin:140:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def event_offset(sample: int, playhead: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val f1 = if ((sample > playhead)) {
      val t3 = (sample - playhead)
      val e4 = not(in_u64(t3))
      val f2 = if (e4) { ...f0, done: true, fault: true } else { ...f0, ret: t3, done: true }
      f2
    } else {
      f0
    }
    val f5 = if (f1.done) f1 else {
      val f6 = { ...f1, ret: 0, done: true }
      f6
    }
    { ret: f5.ret, fault: f5.fault }
  }
  
  // decisions.odin:152:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def frames_until(deadline_total: int, run_frames: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val f1 = if ((deadline_total > run_frames)) {
      val t3 = (deadline_total - run_frames)
      val e4 = not(in_u64(t3))
      val f2 = if (e4) { ...f0, done: true, fault: true } else { ...f0, ret: t3, done: true }
      f2
    } else {
      f0
    }
    val f5 = if (f1.done) f1 else {
      val f6 = { ...f1, ret: 0, done: true }
      f6
    }
    { ret: f5.ret, fault: f5.fault }
  }
  
  // decisions.odin:160:1
  pure def boundary_fires_now(distance: int, remaining: int): { ret: bool, fault: bool } = {
    val f0 = { done: false, fault: false, ret: false }
    val f1 = { ...f0, ret: (distance < remaining), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // decisions.odin:165:1
  pure def boundary_pending(distance: int, remaining: int): { ret: bool, fault: bool } = {
    val f0 = { done: false, fault: false, ret: false }
    val f1 = { ...f0, ret: (distance == remaining), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // decisions.odin:171:1
  pure def event_precedes_wrap(event_tick: int, loop_end_tick: int): { ret: bool, fault: bool } = {
    val f0 = { done: false, fault: false, ret: false }
    val f1 = { ...f0, ret: (event_tick < loop_end_tick), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // decisions.odin:175:1
  pure def loop_is_active(u_enabled: bool, start_tick: int, end_tick: int): { ret: bool, fault: bool } = {
    val f0 = { done: false, fault: false, ret: false }
    val f1 = { ...f0, ret: (u_enabled and (start_tick < end_tick)), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // decisions.odin:180:1
  pure def needs_rebase(run_frames: int): { ret: bool, fault: bool } = {
    val f0 = { done: false, fault: false, ret: false }
    val f1 = { ...f0, ret: (run_frames > RUN_REBASE_LIMIT), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // decisions.odin:187:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def loop_wrap_tick(start_tick: int, end_tick: int, tick: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val f1 = if (((start_tick < end_tick) and (end_tick <= tick))) {
      val t3 = (tick - start_tick)
      val e4 = not(in_u64(t3))
      val t5 = (end_tick - start_tick)
      val e6 = not(in_u64(t5))
      val e7 = e4 or e6 or (t5 == 0)
      val t8 = (start_tick + rem_trunc(t3, t5))
      val e9 = e7 or not(in_u64(t8))
      val f2 = if (e9) { ...f0, done: true, fault: true } else { ...f0, ret: t8, done: true }
      f2
    } else {
      f0
    }
    val f10 = if (f1.done) f1 else {
      val f11 = { ...f1, ret: tick, done: true }
      f11
    }
    { ret: f10.ret, fault: f10.fault }
  }
  
  // decisions.odin:196:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def trainer_steps(pass: int, passes_per_step: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0, l2_d: 0 }
    val f1 = { ...f0, l2_d: passes_per_step }
    val f2 = if ((f1.l2_d == 0)) {
      val f3 = { ...f1, l2_d: 1 }
      f3
    } else {
      f1
    }
    val e5 = (f2.l2_d == 0)
    val f4 = if (e5) { ...f2, done: true, fault: true } else { ...f2, ret: div_trunc(pass, f2.l2_d), done: true }
    { ret: f4.ret, fault: f4.fault }
  }
  
  // decisions.odin:206:1
  pure def note_key_valid(channel: int, note: int): { ret: bool, fault: bool } = {
    val f0 = { done: false, fault: false, ret: false }
    val f1 = { ...f0, ret: ((channel < NOTE_CHANNELS) and (note < NOTE_KEYS)), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // decisions.odin:211:1
  pure def note_word(note: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val e2 = (6 < 0 or 6 >= 8)
    val f1 = if (e2) { ...f0, done: true, fault: true } else { ...f0, ret: shr_raw(note, 6), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // decisions.odin:216:1
  pure def note_bit(note: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t2 = wrap_u8(bit_combine(0, note, 63, 8))
    val e3 = (t2 < 0 or t2 >= 64)
    val f1 = if (e3) { ...f0, done: true, fault: true } else { ...f0, ret: wrap_u64(shl_raw(1, t2)), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // decisions.odin:223:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def mask_release(current: int, target: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t2 = (current - wrap_u64(bit_combine(0, current, target, 64)))
    val e3 = not(in_u64(t2))
    val f1 = if (e3) { ...f0, done: true, fault: true } else { ...f0, ret: t2, done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // decisions.odin:228:1
  pure def mask_keep(current: int, target: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val f1 = { ...f0, ret: wrap_u64(bit_combine(0, current, target, 64)), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
}
