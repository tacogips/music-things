package main

// Replay of odin/smb/stream.qnt ITF traces against the production smb
// package (N=8, D=2, shift=1, 44100 Hz; valid samples are silence).
// Only op and n drive the production calls; prior, slot, dirty, status,
// written, hops, pending and latency are compared after every step,
// silent prefixes are checked numerically, and canary suffixes plus
// error-path outputs and work buffers are checked bitwise. Usage:
// replay TRACE...

import smb ".."
import q "../../../quint-odin"
import "core:fmt"
import "core:mem"
import "core:os"

CANARY :: f32(0.777)

State :: struct {
	sh:            smb.Shifter,
	work:          []f32,
	work_before:   []f32,
	in_buf:        []f32,
	out_buf:       []f32,
	started:       bool,
	prior:         int,
	active_before: bool,
	op:            string,
	n:             int,
	status_str:    string,
	written:       int,
	hops:          int,
}

Expected :: struct {
	op:            string,
	n:             int,
	prior:         int,
	active_before: bool,
	slot:          int,
	dirty:         bool,
	status:        string,
	written:       int,
	hops:          int,
}

Action :: struct {
	op: string,
	n:  int,
}

status_name :: proc(s: smb.Status) -> string {
	switch s {
	case .Ok: return "Ok"
	case .Inactive: return "Inactive"
	case .Already_Live: return "Already_Live"
	case .Frame_Range: return "Frame_Range"
	case .Not_Power_Of_Two: return "Not_Power_Of_Two"
	case .Bad_Osamp: return "Bad_Osamp"
	case .Bad_Shift: return "Bad_Shift"
	case .Bad_Rate: return "Bad_Rate"
	case .Bad_Slice: return "Bad_Slice"
	case .Overflow: return "Overflow"
	case .Short_Storage: return "Short_Storage"
	case .Length: return "Length"
	case .Short_Output: return "Short_Output"
	case .Overlap: return "Overlap"
	case .Nonfinite: return "Nonfinite"
	case .Sample_Range: return "Sample_Range"
	}
	return "?"
}

fill_all :: proc(buf: []f32, v: f32) {
	for i in 0 ..< len(buf) {
		buf[i] = v
	}
}

silent_prefix :: proc(buf: []f32) -> bool {
	for v in buf {
		// Numeric zero: -0.0 from silent synthesis is accepted.
		if v != 0 || !smb_is_finite(v) {
			return false
		}
	}
	return true
}

smb_is_finite :: proc "contextless" (x: f32) -> bool {
	return x == x && x - x == 0
}

bits_eq :: proc(a, b: []f32) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if transmute(u32)a[i] != transmute(u32)b[i] {
			return false
		}
	}
	return true
}

snapshot_work :: proc(st: ^State) {
	copy(st.work_before, st.work)
}

canary_range :: proc(buf: []f32) -> bool {
	c := transmute(u32)CANARY
	for v in buf {
		if transmute(u32)v != c {
			return false
		}
	}
	return true
}

valid_n :: proc(op: string, n: int) -> bool {
	switch op {
	case "init", "reset":
		return n == 0
	case "process":
		return n == 0 || n == 1 || n == 3 || n == 4 || n == 5 || n == 10
	case "flush":
		return n == 0 || n == 11 || n == 12 || n == 13 || n == 14 || n == 15 || n == 16
	case "bad", "short":
		return n == 5
	}
	return false
}

fields_exact :: proc(row: q.Record) -> q.Decode_Error {
	return q.require_exact_fields(row, {"op", "n", "prior", "activeBefore", "slot", "dirty", "status", "written", "hops"})
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (Action, q.Decode_Error) {
	_ = a
	if err := fields_exact(row); err != nil {
		return Action{}, err
	}
	op, oerr := q.expect_string(q.field_value(row, "op"))
	if oerr != nil {
		return Action{}, oerr
	}
	n, nerr := q.expect_int(q.field_value(row, "n"), i64)
	if nerr != nil {
		return Action{}, nerr
	}
	if !valid_n(op, int(n)) {
		return Action{}, q.Decode_Fault{.Type_Mismatch, "action outside model domain", 0}
	}
	return Action{op = op, n = int(n)}, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (Expected, q.Decode_Error) {
	_ = a
	if err := fields_exact(row); err != nil {
		return Expected{}, err
	}
	e: Expected
	err: q.Decode_Error
	e.op, err = q.expect_string(q.field_value(row, "op"))
	if err != nil { return Expected{}, err }
	n64, err2 := q.expect_int(q.field_value(row, "n"), i64)
	if err2 != nil { return Expected{}, err2 }
	e.n = int(n64)
	p64, err3 := q.expect_int(q.field_value(row, "prior"), i64)
	if err3 != nil { return Expected{}, err3 }
	e.prior = int(p64)
	e.active_before, err = q.expect_bool(q.field_value(row, "activeBefore"))
	if err != nil { return Expected{}, err }
	s64, err4 := q.expect_int(q.field_value(row, "slot"), i64)
	if err4 != nil { return Expected{}, err4 }
	e.slot = int(s64)
	e.dirty, err = q.expect_bool(q.field_value(row, "dirty"))
	if err != nil { return Expected{}, err }
	e.status, err = q.expect_string(q.field_value(row, "status"))
	if err != nil { return Expected{}, err }
	w64, err5 := q.expect_int(q.field_value(row, "written"), i64)
	if err5 != nil { return Expected{}, err5 }
	e.written = int(w64)
	h64, err6 := q.expect_int(q.field_value(row, "hops"), i64)
	if err6 != nil { return Expected{}, err6 }
	e.hops = int(h64)
	return e, nil
}

cleanup_state :: proc(st: ^State) {
	if st.started {
		smb.deinit(&st.sh)
	}
	if st.work != nil {
		delete(st.work)
	}
	if st.work_before != nil {
		delete(st.work_before)
	}
	if st.in_buf != nil {
		delete(st.in_buf)
	}
	if st.out_buf != nil {
		delete(st.out_buf)
	}
	st^ = State{}
}

apply_init :: proc(st: ^State, act: Action) -> bool {
	if act.op != "init" || act.n != 0 {
		return false
	}
	cfg := smb.Config{frame = 8, osamp = 2, shift = 1, sample_rate = 44100}
	need, rst := smb.required(cfg)
	if rst != .Ok {
		return false
	}
	st.work = make([]f32, need)
	st.work_before = make([]f32, need)
	st.in_buf = make([]f32, 16)
	st.out_buf = make([]f32, 16)
	if ist := smb.init(&st.sh, cfg, st.work); ist != .Ok {
		cleanup_state(st)
		return false
	}
	st.started = true
	st.prior = 0
	st.active_before = false
	st.op = act.op
	st.n = act.n
	st.status_str = "Ok"
	st.written = 0
	st.hops = 0
	return true
}

apply_step :: proc(st: ^State, act: Action) -> bool {
	if !st.started {
		return false
	}
	snap, sst := smb.snapshot(&st.sh)
	if sst != .Ok {
		return false
	}
	st.prior = snap.slot
	st.active_before = snap.dirty
	st.op = act.op
	st.n = act.n
	st.written = 0
	st.hops = 0
	st.status_str = "Ok"
	switch act.op {
	case "process":
		fill_all(st.in_buf, 0)
		fill_all(st.out_buf, CANARY)
		snapshot_work(st)
		pw, phops, pstatus := smb.process(&st.sh, st.in_buf[:act.n], st.out_buf[:act.n])
		st.written = pw
		st.hops = phops
		st.status_str = status_name(pstatus)
		if pstatus == .Ok {
			if pw != act.n || !silent_prefix(st.out_buf[:pw]) || !canary_range(st.out_buf[pw:]) {
				return false
			}
		} else if !canary_range(st.out_buf) || !bits_eq(st.work_before, st.work) {
			return false
		}
	case "flush":
		fill_all(st.out_buf, CANARY)
		snapshot_work(st)
		fw, fhops, fstatus := smb.flush(&st.sh, st.out_buf[:act.n])
		st.written = fw
		st.hops = fhops
		st.status_str = status_name(fstatus)
		if fstatus == .Ok {
			if !silent_prefix(st.out_buf[:fw]) || !canary_range(st.out_buf[fw:]) {
				return false
			}
		} else if !canary_range(st.out_buf) || !bits_eq(st.work_before, st.work) {
			return false
		}
	case "reset":
		rstatus := smb.reset(&st.sh)
		st.status_str = status_name(rstatus)
		if rstatus != .Ok {
			return false
		}
	case "bad":
		fill_all(st.in_buf, 0)
		st.in_buf[4] = transmute(f32)u32(0x7fc00000)
		fill_all(st.out_buf, CANARY)
		snapshot_work(st)
		bw, bhops, bstatus := smb.process(&st.sh, st.in_buf[:5], st.out_buf[:5])
		st.written = bw
		st.hops = bhops
		st.status_str = status_name(bstatus)
		if !canary_range(st.out_buf) || (bstatus != .Ok && !bits_eq(st.work_before, st.work)) {
			return false
		}
	case "short":
		fill_all(st.in_buf, 0)
		fill_all(st.out_buf, CANARY)
		snapshot_work(st)
		sw, shops, sstatus := smb.process(&st.sh, st.in_buf[:5], st.out_buf[:4])
		st.written = sw
		st.hops = shops
		st.status_str = status_name(sstatus)
		if !canary_range(st.out_buf) || (sstatus != .Ok && !bits_eq(st.work_before, st.work)) {
			return false
		}
	case:
		return false
	}
	return true
}

compare_state :: proc(st: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	snap, sst := smb.snapshot(&st.sh)
	ok := q.check_field(diffs, "op", e.op, st.op)
	ok = q.check_field(diffs, "n", e.n, st.n) && ok
	ok = q.check_field(diffs, "prior", e.prior, st.prior) && ok
	ok = q.check_field(diffs, "activeBefore", e.active_before, st.active_before) && ok
	if sst != .Ok {
		ok = q.check_field(diffs, "status", e.status, st.status_str) && ok
		return false
	}
	ok = q.check_field(diffs, "slot", e.slot, snap.slot) && ok
	ok = q.check_field(diffs, "dirty", e.dirty, snap.dirty) && ok
	ok = q.check_field(diffs, "status", e.status, st.status_str) && ok
	ok = q.check_field(diffs, "written", e.written, st.written) && ok
	ok = q.check_field(diffs, "hops", e.hops, st.hops) && ok
	// N=8, D=2: latency L=4; pending is 0 when clean, 12 when dirty at
	// slot 0 (L+N), else 16-slot (pad H-slot plus L+N).
	lat, lst := smb.latency(&st.sh)
	ok = q.check_field(diffs, "latency", 4, lat) && ok
	if lst != .Ok {
		ok = false
	}
	expected_pending := 0
	if snap.dirty {
		if snap.slot == 0 {
			expected_pending = 12
		} else {
			expected_pending = 16 - snap.slot
		}
	}
	pend, pst := smb.pending(&st.sh)
	ok = q.check_field(diffs, "pending", expected_pending, pend) && ok
	if pst != .Ok {
		ok = false
	}
	return ok
}

action_name :: proc(act: Action) -> string {
	return act.op
}

smb_driver :: proc() -> q.Driver(State, Expected, Action) {
	return q.Driver(State, Expected, Action) {
		name            = "smb",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare_state,
		action_name     = action_name,
		cleanup         = cleanup_state,
	}
}

main :: proc() {
	args := os.args
	if len(args) < 2 {
		fmt.eprintfln("usage: %s TRACE...", args[0])
		os.exit(2)
	}
	passed := 0
	for path in args[1:] {
		f: q.Failure
		if !q.replay_file(smb_driver(), path, &f) {
			q.print_failure(f, args[0])
			q.destroy_failure(&f)
			os.exit(1)
		}
		passed += 1
	}
	fmt.printfln("Replayed %d traces", passed)
}
