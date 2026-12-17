package rt

import "core:log"
import "core:math"
import "core:testing"

// 48 kHz, 480 PPQN, 120 BPM: one tick is 50 frames at speed 1.

Abs_Off :: struct {
    frame: u64,
    ch:    u8,
    note:  u8,
}

TRACE_CAP :: 512

Trace :: struct {
    ev:     [TRACE_CAP]Abs_Event,
    nev:    int,
    off:    [128]Abs_Off,
    noff:   int,
    frames: u64, // frames rendered so far, tails included
}

// Fold the recorder into absolute frames and verify the render spans: contiguous
// from offset 0 and covering exactly `frames` frames. Resets the recorder.
trace_absorb :: proc(tr: ^Trace, rec: ^Recorder, frames: int) -> bool {
    ok := !rec.overflow
    pos := 0
    for i in 0 ..< rec.n {
        it := rec.items[i]
        switch it.kind {
        case .Render:
            if it.a != pos || it.b <= 0 {
                ok = false
            }
            pos += it.b
        case .Event:
            if it.a != pos || tr.nev >= TRACE_CAP {
                ok = false
            } else {
                tr.ev[tr.nev] = Abs_Event{tr.frames + u64(it.a), it.id}
                tr.nev += 1
            }
        case .Note_Off:
            if it.a != pos || tr.noff >= 128 {
                ok = false
            } else {
                tr.off[tr.noff] = Abs_Off{tr.frames + u64(it.a), u8(it.b), u8(it.c)}
                tr.noff += 1
            }
        }
    }
    if pos != frames {
        ok = false
    }
    tr.frames += u64(frames)
    rec_reset(rec)
    return ok
}

Rig :: struct {
    f:   Fixture,
    tr:  Trace,
    rec: Recorder,
}

tev :: proc(tick: u64, order: u32, kind: Midi_Kind, ch: u8, note: u8, id: u32) -> Tick_Event(Midi) {
    return Tick_Event(Midi){tick = tick, order = order, payload = Midi{kind = kind, ch = ch, note = note, id = id}}
}

rig_init :: proc(r: ^Rig, input: []Tick_Event(Midi), interval: int = 2, changes: []Tempo_Change = nil) -> bool {
    r.tr = {}
    rec_reset(&r.rec)
    return fixture_init(&r.f, input, interval, changes)
}

rig_block :: proc(t: ^testing.T, r: ^Rig, frames: int, loc := #caller_location) {
    sink := make_tr_sink(&r.rec)
    st := transport_process_block(&r.f.transport, frames, &sink)
    testing.expect_value(t, st, Block_Status.Ok, loc)
    ok := trace_absorb(&r.tr, &r.rec, frames)
    testing.expect(t, ok, "render spans must be contiguous and cover [0, F) exactly", loc = loc)
}

rig_do :: proc(t: ^testing.T, r: ^Rig, c: Transport_Command, loc := #caller_location) {
    sink := make_tr_sink(&r.rec)
    ok := transport_apply_command(&r.f.transport, c, &sink)
    testing.expect(t, ok, "command applied", loc = loc)
    testing.expect(t, trace_absorb(&r.tr, &r.rec, 0), "commands never render", loc = loc)
}

expect_events :: proc(t: ^testing.T, tr: ^Trace, frames: []u64, ids: []u32, loc := #caller_location) {
    testing.expect_value(t, tr.nev, len(frames), loc)
    for i in 0 ..< min(tr.nev, len(frames)) {
        testing.expect_value(t, tr.ev[i].frame, frames[i], loc)
        testing.expect_value(t, tr.ev[i].id, ids[i], loc)
    }
}

Off_Want :: struct {
    frame: u64,
    ch:    u8,
    note:  u8,
}

expect_offs :: proc(t: ^testing.T, tr: ^Trace, want: []Off_Want, loc := #caller_location) {
    testing.expect_value(t, tr.noff, len(want), loc)
    for i in 0 ..< min(tr.noff, len(want)) {
        testing.expect_value(t, tr.off[i].frame, want[i].frame, loc)
        testing.expect_value(t, tr.off[i].ch, want[i].ch, loc)
        testing.expect_value(t, tr.off[i].note, want[i].note, loc)
    }
}

// ---------------------------------------------------------------- active notes

@(test)
notes_all_keys_and_invalid :: proc(t: ^testing.T) {
    n: Active_Notes
    testing.expect_value(t, notes_count(&n), 0)
    for ch in u8(0) ..< 16 {
        for note in u8(0) ..< 128 {
            testing.expect(t, !notes_is_active(&n, ch, note), "starts clear")
            notes_on(&n, ch, note)
            testing.expect(t, notes_is_active(&n, ch, note), "set")
            testing.expect_value(t, notes_count(&n), 1)
            notes_on(&n, ch, note) // repeated on is idempotent
            testing.expect_value(t, notes_count(&n), 1)
            notes_off(&n, ch, note)
            testing.expect(t, !notes_is_active(&n, ch, note), "cleared")
            notes_off(&n, ch, note) // repeated off is idempotent
            testing.expect_value(t, notes_count(&n), 0)
        }
    }
    // Boundary keys and invalid keys.
    notes_on(&n, 0, 0)
    notes_on(&n, 15, 127)
    notes_on(&n, 0, 63)
    notes_on(&n, 0, 64)
    notes_on(&n, 16, 60)
    notes_on(&n, 0, 128)
    notes_on(&n, 255, 255)
    testing.expect_value(t, notes_count(&n), 4)
    testing.expect(t, !notes_is_active(&n, 16, 60), "invalid channel is never active")
    testing.expect(t, !notes_is_active(&n, 0, 128), "invalid note is never active")
    notes_off(&n, 16, 60)
    notes_off(&n, 0, 128)
    testing.expect_value(t, notes_count(&n), 4)
    // Ascending enumeration by channel, then pitch.
    want := [?][2]u8{{0, 0}, {0, 63}, {0, 64}, {15, 127}}
    from := 0
    for w in want {
        ch, note, next, ok := notes_next(&n, from)
        testing.expect(t, ok, "next exists")
        testing.expect_value(t, ch, w[0])
        testing.expect_value(t, note, w[1])
        from = next
    }
    _, _, _, more := notes_next(&n, from)
    testing.expect(t, !more, "enumeration ends")
    notes_clear(&n)
    testing.expect_value(t, notes_count(&n), 0)
}

@(test)
notes_difference_matches_independent_model :: proc(t: ^testing.T) {
    rng := Rng{state = 0xC0FFEE1234567}
    for _ in 0 ..< 200 {
        a, b: Active_Notes
        ma, mb: [16][128]bool
        for _ in 0 ..< 60 {
            ch := u8(rng_below(&rng, 16))
            note := u8(rng_below(&rng, 128))
            notes_on(&a, ch, note)
            ma[ch][note] = true
            ch2 := u8(rng_below(&rng, 16))
            note2 := u8(rng_below(&rng, 128))
            notes_on(&b, ch2, note2)
            mb[ch2][note2] = true
        }
        d := notes_difference(&a, &b)
        from := 0
        for ch in 0 ..< 16 {
            for note in 0 ..< 128 {
                if ma[ch][note] && !mb[ch][note] {
                    gc, gn, next, ok := notes_next(&d, from)
                    testing.expect(t, ok && int(gc) == ch && int(gn) == note, "ascending difference")
                    from = next
                }
            }
        }
        _, _, _, more := notes_next(&d, from)
        testing.expect(t, !more, "no extra differences")
        // Partition: kept + released == current, and they are disjoint.
        kept := a
        notes_intersect(&kept, &b)
        testing.expect_value(t, notes_count(&kept) + notes_count(&d), notes_count(&a))
    }
}

// ---------------------------------------------------------------- seek policies

ref_events :: proc() -> [4]Tick_Event(Midi) {
    return {
        tev(0, 0, .Note_On, 0, 60, 1),
        tev(0, 1, .Note_On, 0, 64, 2),
        tev(300, 0, .Note_Off, 0, 64, 3),
        tev(1000, 0, .Note_Off, 0, 60, 4),
    }
}

@(test)
transport_carry_vs_release_all_on_seek :: proc(t: ^testing.T) {
    r: Rig
    input := ref_events()
    testing.expect(t, rig_init(&r, input[:]), "init")
    rig_do(t, &r, cmd_play())
    rig_block(t, &r, 100)
    expect_events(t, &r.tr, []u64{0, 0}, []u32{1, 2})
    testing.expect(t, notes_is_active(transport_active_notes(&r.f.transport), 0, 60), "60 sounding")
    testing.expect(t, notes_is_active(transport_active_notes(&r.f.transport), 0, 64), "64 sounding")
    rig_do(t, &r, cmd_seek_tick(500))
    expect_offs(t, &r.tr, []Off_Want{{100, 0, 64}})
    testing.expect(t, notes_is_active(transport_active_notes(&r.f.transport), 0, 60), "60 carried")
    testing.expect(t, !notes_is_active(transport_active_notes(&r.f.transport), 0, 64), "64 released")

    r2: Rig
    testing.expect(t, rig_init(&r2, input[:]), "init")
    rig_do(t, &r2, cmd_set_seek_policy(.Release_All))
    rig_do(t, &r2, cmd_play())
    rig_block(t, &r2, 100)
    rig_do(t, &r2, cmd_seek_tick(500))
    expect_offs(t, &r2.tr, []Off_Want{{100, 0, 60}, {100, 0, 64}})
    testing.expect_value(t, notes_count(transport_active_notes(&r2.f.transport)), 0)
}

@(test)
transport_seek_target_edges :: proc(t: ^testing.T) {
    input := ref_events()
    Case :: struct {
        target: u64,
        policy: Seek_Policy,
        want:   []Off_Want,
    }
    // Exact-target events are not part of the destination state: the note-off at
    // tick 300 has not happened yet when seeking to 300.
    cases := [?]Case {
        {300, .Carry_Held_Notes, []Off_Want{}},
        {301, .Carry_Held_Notes, []Off_Want{{100, 0, 64}}},
        {0, .Carry_Held_Notes, []Off_Want{{100, 0, 60}, {100, 0, 64}}},
        {1000, .Carry_Held_Notes, []Off_Want{{100, 0, 64}}},
        {1001, .Carry_Held_Notes, []Off_Want{{100, 0, 60}, {100, 0, 64}}},
        {300, .Release_All, []Off_Want{{100, 0, 60}, {100, 0, 64}}},
    }
    for cs in cases {
        r: Rig
        testing.expect(t, rig_init(&r, input[:]), "init")
        rig_do(t, &r, cmd_set_seek_policy(cs.policy))
        rig_do(t, &r, cmd_play())
        rig_block(t, &r, 100)
        r.tr.noff = 0
        rig_do(t, &r, cmd_seek_tick(cs.target))
        expect_offs(t, &r.tr, cs.want)
    }
    // Absent voices: seeking from a silent transport emits nothing and never
    // synthesizes note-ons.
    r: Rig
    testing.expect(t, rig_init(&r, input[:]), "init")
    rig_do(t, &r, cmd_seek_tick(500))
    testing.expect_value(t, r.tr.noff, 0)
    testing.expect_value(t, notes_count(transport_active_notes(&r.f.transport)), 0)
}

@(test)
transport_checkpoint_intervals_agree_with_brute_force :: proc(t: ^testing.T) {
    rng := Rng{state = 0xBADC0DE5}
    input: [40]Tick_Event(Midi)
    for i in 0 ..< 40 {
        k := Midi_Kind(rng_below(&rng, 3))
        input[i] = tev(rng_below(&rng, 120), u32(rng_below(&rng, 3)), k, u8(rng_below(&rng, 3)), u8(rng_below(&rng, 4)), u32(i))
    }
    intervals := [?]int{1, 2, 3, 7, 39, 40, 41, 1000}
    for k in intervals {
        r: Rig
        testing.expect(t, rig_init(&r, input[:], k), "init")
        tr := &r.f.transport
        need, _ := transport_required_checkpoints(40, k)
        testing.expect_value(t, len(tr.checkpoints), need)
        for target in u64(0) ..= 125 {
            // Independent fold over the sorted events strictly before the target.
            want: Active_Notes
            for i in 0 ..< 40 {
                if tr.events[i].tick < target {
                    notes_apply(&want, midi_classify(&tr.events[i].payload))
                }
            }
            got := transport_notes_at_tick(tr, target)
            testing.expect(t, got == want, "checkpointed fold equals brute-force fold")
        }
    }
}

// ---------------------------------------------------------------- commands and tails

@(test)
transport_queued_commands_and_stop :: proc(t: ^testing.T) {
    r: Rig
    input := [?]Tick_Event(Midi){tev(0, 0, .Note_On, 0, 60, 1), tev(4, 0, .Note_Off, 0, 60, 2)}
    testing.expect(t, rig_init(&r, input[:]), "init")
    ring_backing: [16]Transport_Command
    ring: Ring(Transport_Command)
    testing.expect_value(t, ring_init(&ring, ring_backing[:], 16), Ring_Error.None)
    p := ring_producer(&ring)
    c := ring_consumer(&ring)
    sink := make_tr_sink(&r.rec)

    testing.expect(t, producer_try_push(p, cmd_set_speed(2)), "push speed")
    testing.expect(t, producer_try_push(p, cmd_play()), "push play")
    testing.expect_value(t, transport_drain_commands(&r.f.transport, c, &sink, DRAIN_UNLIMITED), 2)
    snap := transport_snapshot(&r.f.transport)
    testing.expect(t, snap.is_playing, "playing")
    testing.expect_value(t, snap.speed_ratio, 2.0)
    rig_block(t, &r, 128)
    // At 2x, 4 ticks = 100 frames.
    expect_events(t, &r.tr, []u64{0, 100}, []u32{1, 2})

    testing.expect(t, producer_try_push(p, cmd_stop()), "push stop")
    testing.expect_value(t, transport_drain_commands(&r.f.transport, c, &sink, DRAIN_UNLIMITED), 1)
    snap = transport_snapshot(&r.f.transport)
    testing.expect(t, !snap.is_playing, "stopped")
    testing.expect_value(t, snap.playhead_tick, 0.0)
    testing.expect_value(t, snap.elapsed_samples, u64(128))
    testing.expect_value(t, snap.speed_ratio, 2.0) // no trainer: speed preserved
    testing.expect_value(t, transport_cursor(&r.f.transport), 0)

    // Budgeted drain: at most min(entry count, budget); the rest waits.
    for _ in 0 ..< 5 {
        testing.expect(t, producer_try_push(p, cmd_pause()), "queue")
    }
    testing.expect_value(t, transport_drain_commands(&r.f.transport, c, &sink, 2), 2)
    testing.expect_value(t, consumer_len(c), 3)
    testing.expect_value(t, transport_drain_commands(&r.f.transport, c, &sink, 0), 0)
    testing.expect_value(t, transport_drain_commands(&r.f.transport, c, &sink, DRAIN_UNLIMITED), 3)
    // A full command ring rejects without overwriting the oldest.
    for i in 0 ..< 16 {
        testing.expect(t, producer_try_push(p, cmd_seek_tick(u64(i))), "fill")
    }
    testing.expect(t, !producer_try_push(p, cmd_seek_tick(999)), "full: rejected, caller retains it")
    first, _ := consumer_peek(c)
    testing.expect_value(t, first.tick, u64(0))
}

@(test)
transport_paused_blocks_render_tails_and_count_elapsed :: proc(t: ^testing.T) {
    r: Rig
    input := [?]Tick_Event(Midi){tev(0, 0, .Note_On, 0, 60, 1), tev(40, 0, .Note_Off, 0, 60, 2)}
    testing.expect(t, rig_init(&r, input[:]), "init")
    rig_block(t, &r, 256) // stopped: one tail span
    snap := transport_snapshot(&r.f.transport)
    testing.expect_value(t, snap.elapsed_samples, u64(256))
    testing.expect_value(t, snap.playhead_tick, 0.0)
    testing.expect_value(t, transport_cursor(&r.f.transport), 0)
    testing.expect_value(t, r.tr.nev, 0)

    rig_do(t, &r, cmd_play())
    rig_block(t, &r, 100)
    tick_before := transport_snapshot(&r.f.transport).playhead_tick
    cursor_before := transport_cursor(&r.f.transport)
    testing.expect(t, math.abs(tick_before - 2.0) < 1e-9, "100 frames is 2 ticks")
    rig_do(t, &r, cmd_pause())
    rig_do(t, &r, cmd_pause()) // second pause releases nothing more
    expect_offs(t, &r.tr, []Off_Want{{356, 0, 60}})
    rig_block(t, &r, 256)
    testing.expect_value(t, transport_snapshot(&r.f.transport).playhead_tick, tick_before)
    testing.expect_value(t, transport_cursor(&r.f.transport), cursor_before)
    testing.expect_value(t, transport_snapshot(&r.f.transport).elapsed_samples, u64(256 + 100 + 256))

    // Resume in place: the note is not reconstructed.
    rig_do(t, &r, cmd_play())
    rig_block(t, &r, 1000)
    testing.expect(t, !notes_is_active(transport_active_notes(&r.f.transport), 0, 60), "no reconstructed voice")
    rig_do(t, &r, cmd_stop())
    snap = transport_snapshot(&r.f.transport)
    testing.expect_value(t, snap.elapsed_samples, u64(256 + 100 + 256 + 1000))
    testing.expect(t, !snap.is_playing, "stopped")
    testing.expect_value(t, snap.playhead_tick, 0.0)
}

// ---------------------------------------------------------------- loops

setup_loop_reference :: proc(t: ^testing.T, r: ^Rig) {
    input := [?]Tick_Event(Midi){
        tev(10, 0, .Note_On, 0, 60, 1),
        tev(15, 0, .Note_Off, 0, 60, 2),
        tev(18, 0, .Control, 0, 0, 3),
    }
    testing.expect(t, rig_init(r, input[:]), "init")
    trainer, err := speed_trainer_init(0.5, 1.0, 0.5, 1)
    testing.expect_value(t, err, Clock_Error.None)
    rig_do(t, r, cmd_set_loop(Loop_Region{10, 20, true}))
    rig_do(t, r, cmd_set_speed_trainer(trainer, true))
    rig_do(t, r, cmd_seek_tick(10))
    rig_do(t, r, cmd_play())
}

check_loop_reference :: proc(t: ^testing.T, r: ^Rig, total_frames: u64) {
    expect_events(
        t,
        &r.tr,
        []u64{0, 500, 800, 1000, 1250, 1400, 1500},
        []u32{1, 2, 3, 1, 2, 3, 1},
    )
    testing.expect_value(t, r.tr.noff, 0)
    snap := transport_snapshot(&r.f.transport)
    testing.expect_value(t, snap.loop_pass, u32(2))
    testing.expect_value(t, snap.speed_ratio, 1.0)
    testing.expect_value(t, snap.elapsed_samples, total_frames)
    testing.expect(t, snap.is_playing, "playing")
    // 164 frames into pass 2 at 1x: tick 10 + 164/50.
    testing.expect(t, math.abs(snap.playhead_tick - (10 + 164.0 / 50.0)) < 1e-6, "playhead tick")
    testing.expect_value(t, notes_count(transport_active_notes(&r.f.transport)), 1)
    testing.expect(t, notes_is_active(transport_active_notes(&r.f.transport), 0, 60), "note on from pass 2")
}

@(test)
transport_loop_with_trainer_block_splits_agree :: proc(t: ^testing.T) {
    r: Rig
    // 13 blocks of 128 frames.
    setup_loop_reference(t, &r)
    for _ in 0 ..< 13 {
        rig_block(t, &r, 128)
    }
    check_loop_reference(t, &r, 1664)

    // One block.
    setup_loop_reference(t, &r)
    rig_block(t, &r, 1664)
    check_loop_reference(t, &r, 1664)

    // Splits exactly at the two wraps (1000 and 1500): each wrap is resolved at
    // offset zero of the next block via the pending boundary.
    setup_loop_reference(t, &r)
    rig_block(t, &r, 1000)
    testing.expect(t, transport_has_pending_wrap(&r.f.transport), "wrap pending at the block end")
    testing.expect_value(t, transport_snapshot(&r.f.transport).loop_pass, u32(0))
    rig_block(t, &r, 500)
    testing.expect(t, transport_has_pending_wrap(&r.f.transport), "second wrap pending")
    rig_block(t, &r, 164)
    check_loop_reference(t, &r, 1664)

    // One frame at a time on either side of the boundaries.
    setup_loop_reference(t, &r)
    for _ in 0 ..< 1664 {
        rig_block(t, &r, 1)
    }
    check_loop_reference(t, &r, 1664)
}

@(test)
transport_pending_wrap_survives_pause :: proc(t: ^testing.T) {
    r: Rig
    input := [?]Tick_Event(Midi){tev(10, 0, .Note_On, 0, 60, 1), tev(15, 0, .Control, 0, 0, 2)}
    testing.expect(t, rig_init(&r, input[:]), "init")
    rig_do(t, &r, cmd_set_loop(Loop_Region{10, 20, true}))
    rig_do(t, &r, cmd_seek_tick(10))
    rig_do(t, &r, cmd_play())
    rig_block(t, &r, 500) // loop end is exactly at the end of the block
    testing.expect(t, transport_has_pending_wrap(&r.f.transport), "pending")
    rig_do(t, &r, cmd_pause())
    testing.expect(t, transport_has_pending_wrap(&r.f.transport), "pause preserves the pending boundary")
    rig_block(t, &r, 300) // tails
    rig_do(t, &r, cmd_play())
    rig_block(t, &r, 100)
    testing.expect_value(t, transport_snapshot(&r.f.transport).loop_pass, u32(1))
    // Pass 1 events: tick 10 at the resumed block's offset 0 (absolute 800), tick 15 at +250.
    expect_events(t, &r.tr, []u64{0, 250, 800}, []u32{1, 2, 1})
    // The pending wrap went away with the wrap itself.
    testing.expect(t, !transport_has_pending_wrap(&r.f.transport), "pending consumed")
    // Pass 1 is 100 frames in; 400 more reach its loop end exactly at the block end.
    rig_block(t, &r, 400)
    testing.expect(t, transport_has_pending_wrap(&r.f.transport), "pending again")
    // Seek and SetLoop invalidate a pending boundary.
    rig_do(t, &r, cmd_seek_tick(12))
    testing.expect(t, !transport_has_pending_wrap(&r.f.transport), "seek clears pending")
    rig_block(t, &r, 200)
    testing.expect(t, !transport_has_pending_wrap(&r.f.transport), "no wrap beyond the end after seek")
    testing.expect_value(t, transport_snapshot(&r.f.transport).loop_pass, u32(1))
}

@(test)
transport_set_loop_clears_pending_wrap :: proc(t: ^testing.T) {
    r: Rig
    input := [?]Tick_Event(Midi){tev(10, 0, .Note_On, 0, 60, 1)}
    testing.expect(t, rig_init(&r, input[:]), "init")
    rig_do(t, &r, cmd_set_loop(Loop_Region{10, 20, true}))
    rig_do(t, &r, cmd_seek_tick(10))
    rig_do(t, &r, cmd_play())
    rig_block(t, &r, 500) // loop end is exactly at the end of the block
    testing.expect(t, transport_has_pending_wrap(&r.f.transport), "pending")
    rig_do(t, &r, cmd_set_loop(Loop_Region{10, 20, true}))
    testing.expect(t, !transport_has_pending_wrap(&r.f.transport), "SetLoop clears pending")
}

@(test)
transport_end_ties_and_quantized_events :: proc(t: ^testing.T) {
    r: Rig
    // Speed 200: 0.25 frames per tick. Loop [10, 22) is 3 frames; the event at
    // tick 21 quantizes to the wrap frame but precedes it; the event at the end
    // tick 22 loses to the wrap and never fires.
    input := [?]Tick_Event(Midi){tev(10, 0, .Control, 0, 0, 1), tev(21, 0, .Control, 0, 0, 2), tev(22, 0, .Control, 0, 0, 3)}
    testing.expect(t, rig_init(&r, input[:]), "init")
    rig_do(t, &r, cmd_set_loop(Loop_Region{10, 22, true}))
    rig_do(t, &r, cmd_set_speed(200))
    rig_do(t, &r, cmd_seek_tick(10))
    rig_do(t, &r, cmd_play())
    rig_block(t, &r, 12)
    expect_events(t, &r.tr, []u64{0, 3, 3, 6, 6, 9, 9}, []u32{1, 2, 1, 2, 1, 2, 1})
    testing.expect_value(t, transport_snapshot(&r.f.transport).loop_pass, u32(3))
    testing.expect(t, transport_has_pending_wrap(&r.f.transport), "wrap at the block end stays pending")
    rig_block(t, &r, 6)
    // The pending boundary resolves at offset zero: the earlier event first, then the wrap.
    testing.expect_value(t, r.tr.ev[7].frame, u64(12))
    testing.expect_value(t, r.tr.ev[7].id, u32(2))
    testing.expect_value(t, r.tr.ev[8].frame, u64(12))
    testing.expect_value(t, r.tr.ev[8].id, u32(1))
    testing.expect_value(t, transport_snapshot(&r.f.transport).loop_pass, u32(5))
    for i in 0 ..< r.tr.nev {
        testing.expect(t, r.tr.ev[i].id != 3, "end-tick event never fires")
    }
}

// Regression for review F2: the loop length is fractional in frames (10 ticks at
// 0.25 frames per tick = 2.5), so the loop-end frame is rounded and an event
// strictly before the end may quantize onto or past it. The wrap must survive.
@(test)
transport_wrap_survives_rounded_loop_end :: proc(t: ^testing.T) {
    r: Rig
    input := [?]Tick_Event(Midi){tev(10, 0, .Control, 0, 0, 1), tev(19, 0, .Control, 0, 0, 2), tev(20, 0, .Control, 0, 0, 3)}
    testing.expect(t, rig_init(&r, input[:]), "init")
    rig_do(t, &r, cmd_set_loop(Loop_Region{10, 20, true}))
    rig_do(t, &r, cmd_set_speed(200))
    rig_do(t, &r, cmd_seek_tick(10))
    rig_do(t, &r, cmd_play())
    rig_block(t, &r, 12)
    testing.expect(t, transport_snapshot(&r.f.transport).loop_pass >= 3, "wrap is never dropped")
    for i in 0 ..< r.tr.nev {
        testing.expect(t, r.tr.ev[i].id != 3, "end-tick event never fires")
    }
}

// Review F6: a negative cursor behaves as zero.
@(test)
notes_next_negative_cursor_starts_at_zero :: proc(t: ^testing.T) {
    n: Active_Notes
    notes_on(&n, 0, 5)
    ch, note, next, ok := notes_next(&n, -5)
    testing.expect(t, ok, "found")
    testing.expect_value(t, ch, u8(0))
    testing.expect_value(t, note, u8(5))
    testing.expect_value(t, next, 6)
}

// Companion to the F2 regression: loop [10, 21) at 0.25 frames per tick is 2.75
// frames, rounded up to 3. The event at tick 20 is 2.5 frames from the start,
// rounded to 3, so distance == loop_distance and the wrap must still fire.
@(test)
transport_wrap_survives_equal_rounded_distance :: proc(t: ^testing.T) {
    r: Rig
    input := [?]Tick_Event(Midi){tev(10, 0, .Control, 0, 0, 1), tev(20, 0, .Control, 0, 0, 2), tev(21, 0, .Control, 0, 0, 3)}
    testing.expect(t, rig_init(&r, input[:]), "init")
    rig_do(t, &r, cmd_set_loop(Loop_Region{10, 21, true}))
    rig_do(t, &r, cmd_set_speed(200))
    rig_do(t, &r, cmd_seek_tick(10))
    rig_do(t, &r, cmd_play())
    rig_block(t, &r, 9)
    // Every pass: id 1 at the pass start, id 2 at pass start + 3 (quantized), then the wrap.
    expect_events(t, &r.tr, []u64{0, 3, 3, 6, 6}, []u32{1, 2, 1, 2, 1})
    testing.expect_value(t, transport_snapshot(&r.f.transport).loop_pass, u32(2))
    for i in 0 ..< r.tr.nev {
        testing.expect(t, r.tr.ev[i].id != 3, "end-tick event never fires")
    }
}

@(test)
transport_loop_edge_configurations :: proc(t: ^testing.T) {
    input := [?]Tick_Event(Midi){tev(10, 0, .Control, 0, 0, 1), tev(15, 0, .Control, 0, 0, 2)}
    r: Rig // one rig, re-initialized per case: keeps the test stack small
    // Disabled and reversed regions do not loop.
    {
        testing.expect(t, rig_init(&r, input[:]), "init")
        rig_do(t, &r, cmd_set_loop(Loop_Region{20, 10, true}))
        testing.expect(t, !transport_loop(&r.f.transport).enabled, "reversed region is disabled")
        rig_do(t, &r, cmd_set_loop(Loop_Region{10, 20, false}))
        testing.expect(t, !transport_loop(&r.f.transport).enabled, "disabled stays disabled")
        rig_do(t, &r, cmd_set_loop(Loop_Region{10, 10, true}))
        testing.expect(t, !transport_loop(&r.f.transport).enabled, "empty region is disabled")
        rig_do(t, &r, cmd_play())
        rig_block(t, &r, 2000)
        testing.expect_value(t, transport_snapshot(&r.f.transport).loop_pass, u32(0))
        expect_events(t, &r.tr, []u64{500, 750}, []u32{1, 2})
    }
    // Playback before the start enters the loop naturally; wrap at tick 20 (1000 frames).
    {
        testing.expect(t, rig_init(&r, input[:]), "init")
        rig_do(t, &r, cmd_set_loop(Loop_Region{10, 20, true}))
        rig_do(t, &r, cmd_play())
        rig_block(t, &r, 1100)
        testing.expect_value(t, transport_snapshot(&r.f.transport).loop_pass, u32(1))
        expect_events(t, &r.tr, []u64{500, 750, 1000}, []u32{1, 2, 1})
    }
    // An explicit seek at or beyond the end does not itself trigger a wrap.
    {
        testing.expect(t, rig_init(&r, input[:]), "init")
        rig_do(t, &r, cmd_set_loop(Loop_Region{10, 20, true}))
        rig_do(t, &r, cmd_seek_tick(25))
        rig_do(t, &r, cmd_play())
        rig_block(t, &r, 4000)
        testing.expect_value(t, transport_snapshot(&r.f.transport).loop_pass, u32(0))
        testing.expect_value(t, r.tr.nev, 0)
        rig_do(t, &r, cmd_seek_tick(20)) // exactly at the end
        rig_block(t, &r, 100)
        testing.expect_value(t, transport_snapshot(&r.f.transport).loop_pass, u32(0))
    }
    // Several wraps per block: [10, 12) is 100 frames.
    {
        testing.expect(t, rig_init(&r, input[:]), "init")
        rig_do(t, &r, cmd_set_loop(Loop_Region{10, 12, true}))
        rig_do(t, &r, cmd_seek_tick(10))
        rig_do(t, &r, cmd_play())
        rig_block(t, &r, 950)
        testing.expect_value(t, transport_snapshot(&r.f.transport).loop_pass, u32(9))
        for i in 0 ..< r.tr.nev {
            testing.expect_value(t, r.tr.ev[i].frame % 100, u64(0))
        }
        testing.expect_value(t, r.tr.nev, 10)
    }
    // Pass counter saturates instead of wrapping.
    {
        testing.expect(t, rig_init(&r, input[:]), "init")
        rig_do(t, &r, cmd_set_loop(Loop_Region{10, 12, true}))
        rig_do(t, &r, cmd_seek_tick(10))
        rig_do(t, &r, cmd_play())
        r.f.transport.loop_pass = max(u32) - 1
        rig_block(t, &r, 450)
        testing.expect_value(t, transport_snapshot(&r.f.transport).loop_pass, max(u32))
    }
}

@(test)
transport_sub_sample_loop_guard_makes_progress :: proc(t: ^testing.T) {
    r: Rig
    input := [?]Tick_Event(Midi){tev(10, 0, .Control, 0, 0, 1)}
    testing.expect(t, rig_init(&r, input[:]), "init")
    // Speed 1000: a 2-tick loop is 0.1 frame long and quantizes to zero frames.
    rig_do(t, &r, cmd_set_loop(Loop_Region{10, 12, true}))
    rig_do(t, &r, cmd_set_speed(1000))
    rig_do(t, &r, cmd_seek_tick(10))
    rig_do(t, &r, cmd_play())
    rig_block(t, &r, 64)
    // One zero-distance wrap is allowed; the second renders the remainder as
    // tails, holds position and finishes.
    testing.expect_value(t, transport_snapshot(&r.f.transport).loop_pass, u32(1))
    testing.expect_value(t, transport_snapshot(&r.f.transport).elapsed_samples, u64(64))
    pos := transport_snapshot(&r.f.transport).playhead_tick
    rig_block(t, &r, 64) // and again: still terminates, still advancing elapsed time
    testing.expect_value(t, transport_snapshot(&r.f.transport).playhead_tick, pos)
    testing.expect_value(t, transport_snapshot(&r.f.transport).elapsed_samples, u64(128))
}

@(test)
transport_dense_ties_and_short_loops_are_bounded :: proc(t: ^testing.T) {
    r: Rig
    big: [64]Tick_Event(Midi)
    for i in 0 ..< 64 {
        big[i] = tev(10, u32(i % 4), .Control, 0, 0, u32(i))
    }
    testing.expect(t, rig_init(&r, big[:]), "init")
    rig_do(t, &r, cmd_set_loop(Loop_Region{10, 12, true}))
    rig_do(t, &r, cmd_seek_tick(10))
    rig_do(t, &r, cmd_play())
    // 4 passes of 100 frames, each dispatching all 64 tied events at its start.
    rig_block(t, &r, 450)
    testing.expect_value(t, r.tr.nev, 5 * 64)
    testing.expect_value(t, transport_snapshot(&r.f.transport).loop_pass, u32(4))
    // Tie sequence within a pass: by (order, input index).
    for i in 1 ..< 64 {
        a := r.tr.ev[i - 1].id
        b := r.tr.ev[i].id
        testing.expect(t, a % 4 < b % 4 || (a % 4 == b % 4 && a < b), "stable tie order")
    }
}

// ---------------------------------------------------------------- tempo and speed against independent arithmetic

@(test)
transport_events_match_exact_tempo_arithmetic :: proc(t: ^testing.T) {
    r: Rig
    changes := [?]Tempo_Change{{0, 120}, {960, 60}}
    ticks := [?]u64{0, 1, 959, 960, 1440, 2400, 2401}
    input: [7]Tick_Event(Midi)
    for tk, i in ticks {
        input[i] = tev(tk, 0, .Control, 0, 0, u32(i))
    }
    testing.expect(t, rig_init(&r, input[:], 2, changes[:]), "init")
    rig_do(t, &r, cmd_play())
    rng := Rng{state = 77}
    total := 0
    for total < 200_500 {
        n := 1 + int(rng_below(&rng, 4096))
        rig_block(t, &r, n)
        total += n
    }
    refs := [?]Ref_Seg{{0, 120, 1}, {960, 60, 1}}
    testing.expect_value(t, r.tr.nev, 7)
    for tk, i in ticks {
        n, d := ref_frames(tk, refs[:], 48000, 480, 1, 1)
        testing.expect_value(t, u128(r.tr.ev[i].frame), round_half_up_exact(n, d))
    }
}

@(test)
transport_speed_change_reanchors_without_drift :: proc(t: ^testing.T) {
    r: Rig
    input := [?]Tick_Event(Midi){tev(100, 0, .Control, 0, 0, 1), tev(200, 0, .Control, 0, 0, 2)}
    testing.expect(t, rig_init(&r, input[:]), "init")
    rig_do(t, &r, cmd_play())
    rig_block(t, &r, 2500) // tick 50
    testing.expect(t, math.abs(transport_snapshot(&r.f.transport).playhead_tick - 50) < 1e-9, "tick 50")
    rig_do(t, &r, cmd_set_speed(2))
    // Remaining 50 ticks at 25 frames/tick then 100 ticks.
    rng := Rng{state = 5}
    total := 0
    for total < 6000 {
        n := 1 + int(rng_below(&rng, 700))
        rig_block(t, &r, n)
        total += n
    }
    expect_events(t, &r.tr, []u64{3750, 6250}, []u32{1, 2})
    // Invalid speeds change nothing.
    before := transport_snapshot(&r.f.transport)
    base_tiny := 1e-300
    subnormal := base_tiny * 1e-20 // ~1e-320: speed / rate underflows to zero
    bad := [?]f64{0, -1, math.nan_f64(), math.inf_f64(1), math.inf_f64(-1), subnormal}
    for b in bad {
        sink := make_tr_sink(&r.rec)
        testing.expect(t, transport_apply_command(&r.f.transport, cmd_set_speed(b), &sink), "applied (ignored)")
    }
    after := transport_snapshot(&r.f.transport)
    testing.expect_value(t, after.speed_ratio, before.speed_ratio)
    testing.expect_value(t, after.playhead_tick, before.playhead_tick)
}

@(test)
transport_trainer_install_disable_and_stop :: proc(t: ^testing.T) {
    r: Rig
    input := [?]Tick_Event(Midi){tev(10, 0, .Control, 0, 0, 1)}
    testing.expect(t, rig_init(&r, input[:]), "init")
    trainer, _ := speed_trainer_init(0.5, 1.0, 0.25, 1)
    rig_do(t, &r, cmd_set_speed(3))
    rig_do(t, &r, cmd_set_speed_trainer(trainer, true))
    testing.expect_value(t, transport_snapshot(&r.f.transport).speed_ratio, 0.5) // initial speed applied
    testing.expect_value(t, transport_snapshot(&r.f.transport).loop_pass, u32(0))
    // Manual speed holds until the next trainer update.
    rig_do(t, &r, cmd_set_speed(1.5))
    testing.expect_value(t, transport_snapshot(&r.f.transport).speed_ratio, 1.5)
    // Invalid trainer (zero passes per step) is ignored: state unchanged.
    bad := Speed_Trainer{0.5, 1, 0.25, 0}
    rig_do(t, &r, cmd_set_speed_trainer(bad, true))
    testing.expect_value(t, transport_snapshot(&r.f.transport).speed_ratio, 1.5)

    rig_do(t, &r, cmd_set_loop(Loop_Region{10, 20, true}))
    rig_do(t, &r, cmd_seek_tick(10))
    rig_do(t, &r, cmd_set_speed_trainer(trainer, true)) // reinstall: pass 0, speed 0.5
    rig_do(t, &r, cmd_play())
    rig_block(t, &r, 1000 + 667 + 400) // pass 0 at .5x: 1000, pass 1 at .75x: 667, then pass 2 at 1x
    snap := transport_snapshot(&r.f.transport)
    testing.expect_value(t, snap.loop_pass, u32(2))
    testing.expect_value(t, snap.speed_ratio, 1.0)
    // Disabling resets the pass and retains the speed.
    rig_do(t, &r, cmd_set_speed_trainer(Speed_Trainer{}, false))
    snap = transport_snapshot(&r.f.transport)
    testing.expect_value(t, snap.loop_pass, u32(0))
    testing.expect_value(t, snap.speed_ratio, 1.0)

    // Stop restores the pass-zero speed when a trainer is enabled.
    rig_do(t, &r, cmd_set_speed_trainer(trainer, true))
    rig_do(t, &r, cmd_set_speed(2))
    rig_do(t, &r, cmd_stop())
    snap = transport_snapshot(&r.f.transport)
    testing.expect_value(t, snap.speed_ratio, 0.5)
    testing.expect_value(t, snap.loop_pass, u32(0))
    testing.expect_value(t, snap.playhead_tick, 0.0)
    testing.expect_value(t, snap.elapsed_samples, u64(1000 + 667 + 400)) // configuration and elapsed kept
    testing.expect(t, transport_loop(&r.f.transport).enabled, "loop configuration kept")
}

@(test)
transport_seek_keeps_play_state_and_policy_applies_to_future_jumps :: proc(t: ^testing.T) {
    r: Rig
    input := ref_events()
    testing.expect(t, rig_init(&r, input[:]), "init")
    rig_do(t, &r, cmd_play())
    rig_block(t, &r, 100)
    rig_do(t, &r, cmd_set_seek_policy(.Release_All)) // does not act by itself
    testing.expect_value(t, r.tr.noff, 0)
    testing.expect_value(t, transport_seek_policy(&r.f.transport), Seek_Policy.Release_All)
    rig_do(t, &r, cmd_seek_tick(500))
    expect_offs(t, &r.tr, []Off_Want{{100, 0, 60}, {100, 0, 64}})
    snap := transport_snapshot(&r.f.transport)
    testing.expect(t, snap.is_playing, "still playing")
    testing.expect_value(t, snap.elapsed_samples, u64(100))
    testing.expect_value(t, snap.playhead_tick, 500.0)
    // Events at or after the destination remain pending: the off at 1000 fires 500 ticks later.
    rig_block(t, &r, 500 * 50 + 1)
    testing.expect_value(t, r.tr.ev[r.tr.nev - 1].id, u32(4))
}

// ---------------------------------------------------------------- rejection and preparation

@(test)
transport_rejects_bad_calls_without_mutation :: proc(t: ^testing.T) {
    r: Rig
    input := ref_events()
    testing.expect(t, rig_init(&r, input[:]), "init")
    sink := make_tr_sink(&r.rec)
    tr := &r.f.transport
    testing.expect_value(t, transport_process_block(tr, -1, &sink), Block_Status.Frames_Out_Of_Range)
    testing.expect_value(t, transport_process_block(tr, DEFAULT_MAX_BLOCK_FRAMES + 1, &sink), Block_Status.Frames_Out_Of_Range)
    testing.expect_value(t, transport_process_block(tr, 0, &sink), Block_Status.Ok)
    bad := Transport_Sink(Midi){user = &r.rec, render = tr_on_render}
    testing.expect_value(t, transport_process_block(tr, 8, &bad), Block_Status.Missing_Callback)
    testing.expect(t, !transport_apply_command(tr, cmd_play(), &bad), "missing callbacks reject commands")
    testing.expect(t, !transport_snapshot(tr).is_playing, "state untouched")
    testing.expect_value(t, transport_snapshot(tr).elapsed_samples, u64(0))
    testing.expect_value(t, r.rec.n, 0)
}

@(test)
transport_init_validation :: proc(t: ^testing.T) {
    r: Rig
    input := ref_events()
    // Build a valid map first.
    testing.expect(t, rig_init(&r, input[:]), "init")
    f := &r.f
    tr: Transport(Midi)
    ok_args :: proc(f: ^Fixture, tr: ^Transport(Midi), input: []Tick_Event(Midi), interval: int, classify: proc(p: ^Midi) -> Note_Action) -> Transport_Error {
        return transport_init(tr, f.tempo, f.events[:], f.sort[:], input, f.checkpoints[:], interval, classify)
    }
    testing.expect_value(t, ok_args(f, &tr, input[:], 2, midi_classify), Transport_Error.None)
    testing.expect_value(t, ok_args(f, &tr, input[:], 0, midi_classify), Transport_Error.Invalid_Argument)
    testing.expect_value(t, ok_args(f, &tr, input[:], -1, midi_classify), Transport_Error.Invalid_Argument)
    testing.expect_value(t, ok_args(f, &tr, input[:], 2, nil), Transport_Error.Invalid_Argument)
    small_events: [2]Tick_Event(Midi)
    testing.expect_value(
        t,
        transport_init(&tr, f.tempo, small_events[:], f.sort[:], input[:], f.checkpoints[:], 2, midi_classify),
        Transport_Error.Short_Storage,
    )
    testing.expect_value(
        t,
        transport_init(&tr, f.tempo, f.events[:], small_events[:], input[:], f.checkpoints[:], 2, midi_classify),
        Transport_Error.Short_Storage,
    )
    // 4 events at interval 1 need 5 checkpoints.
    testing.expect_value(
        t,
        transport_init(&tr, f.tempo, f.events[:], f.sort[:], input[:], f.checkpoints[:4], 1, midi_classify),
        Transport_Error.Short_Storage,
    )
    testing.expect_value(
        t,
        transport_init(&tr, f.tempo, f.events[:], f.sort[:], input[:], f.checkpoints[:5], 1, midi_classify),
        Transport_Error.None,
    )
    // Boundaries that f64 frames cannot distinguish are rejected, never turned into events.
    far := [?]Tick_Event(Midi){tev(max(u64), 0, .Control, 0, 0, 1)}
    testing.expect_value(
        t,
        transport_init(&tr, f.tempo, f.events[:], f.sort[:], far[:], f.checkpoints[:], 2, midi_classify),
        Transport_Error.Unrepresentable_Timeline,
    )
    testing.expect_value(
        t,
        transport_init(&tr, f.tempo, f.events[:], f.sort[:], input[:], f.checkpoints[:], 2, midi_classify, -3),
        Transport_Error.Invalid_Argument,
    )
}

@(test)
transport_initial_state :: proc(t: ^testing.T) {
    r: Rig
    input := ref_events()
    testing.expect(t, rig_init(&r, input[:]), "init")
    s := transport_snapshot(&r.f.transport)
    testing.expect(t, !s.is_playing, "stopped")
    testing.expect_value(t, s.playhead_tick, 0.0)
    testing.expect_value(t, s.elapsed_samples, u64(0))
    testing.expect_value(t, s.speed_ratio, 1.0)
    testing.expect_value(t, s.loop_pass, u32(0))
    testing.expect_value(t, transport_seek_policy(&r.f.transport), Seek_Policy.Carry_Held_Notes)
    testing.expect_value(t, transport_loop(&r.f.transport), Loop_Region{})
    testing.expect_value(t, transport_cursor(&r.f.transport), 0)
    testing.expect_value(t, notes_count(transport_active_notes(&r.f.transport)), 0)
    testing.expect_value(t, r.f.transport.max_block_frames, DEFAULT_MAX_BLOCK_FRAMES)
}

// ---------------------------------------------------------------- allocation and efficiency

@(test)
transport_hot_paths_do_not_allocate :: proc(t: ^testing.T) {
    r: Rig
    input := [?]Tick_Event(Midi){
        tev(10, 0, .Note_On, 0, 60, 1),
        tev(15, 0, .Note_Off, 0, 60, 2),
        tev(18, 0, .Control, 0, 0, 3),
    }
    testing.expect(t, rig_init(&r, input[:]), "init")
    trainer, _ := speed_trainer_init(0.5, 1.0, 0.25, 1)
    ring_backing: [8]Transport_Command
    ring: Ring(Transport_Command)
    _ = ring_init(&ring, ring_backing[:], 8)
    p := ring_producer(&ring)
    c := ring_consumer(&ring)
    sink := make_tr_sink(&r.rec)
    counter: Alloc_Counter
    {
        context.allocator = counting_allocator(&counter)
        context.temp_allocator = counting_allocator(&counter)
        for _ in 0 ..< 50 {
            _ = producer_try_push(p, cmd_set_loop(Loop_Region{10, 20, true}))
            _ = producer_try_push(p, cmd_set_speed_trainer(trainer, true))
            _ = producer_try_push(p, cmd_seek_tick(10))
            _ = producer_try_push(p, cmd_play())
            _ = transport_drain_commands(&r.f.transport, c, &sink, DRAIN_UNLIMITED)
            for _ in 0 ..< 20 {
                rec_reset(&r.rec)
                _ = transport_process_block(&r.f.transport, 128, &sink)
            }
            rec_reset(&r.rec)
            _ = transport_apply_command(&r.f.transport, cmd_pause(), &sink)
            _ = transport_process_block(&r.f.transport, 64, &sink) // tails
            _ = transport_process_block(&r.f.transport, -1, &sink) // failure path
            _ = transport_apply_command(&r.f.transport, cmd_set_speed(-1), &sink) // ignored
            _ = transport_apply_command(&r.f.transport, cmd_seek_tick(0), &sink)
            _ = transport_apply_command(&r.f.transport, cmd_stop(), &sink)
            _ = transport_snapshot(&r.f.transport)
        }
    }
    testing.expect_value(t, alloc_total_calls(&counter), u64(0))
    testing.expect_value(t, counter.bytes, u64(0))
}

// Timed batches outside the callbacks; reported with log.infof (formatting happens
// here, never on the measured path; core:log). Assertions are loose: the median must fit a
// block budget; p99 and max are reported so overruns are visible, not hidden.
@(test)
transport_timing_report :: proc(t: ^testing.T) {
    Scenario :: enum {
        Empty, // playing with no event inside the block
        Dense, // 64 events inside the block, no loop
        Wrap, // dense events on a short loop with a speed trainer
        Seek, // seek command + block
        Full_Drain, // a full command ring drained in one call
    }
    RING_SLOTS :: 64
    ITER :: 256
    sizes := [?]int{64, 128, 512}
    for scenario in Scenario {
        for frames in sizes {
            r: Rig
            input: [64]Tick_Event(Midi)
            for i in 0 ..< 64 {
                tick := u64(10 + i % 8)
                if scenario == .Empty {
                    tick = 1 << 40 // far beyond every block: nothing to dispatch
                }
                if scenario == .Dense {
                    // Ticks 0..1 at 50 frames/tick: all 64 events land in
                    // [0, 100) frames, so even a 64-frame block after seeking
                    // to tick 0 dispatches every event.
                    tick = u64(i % 2)
                }
                input[i] = tev(tick, u32(i), .Control, 0, 0, u32(i))
            }
            testing.expect(t, rig_init(&r, input[:]), "init")
            trainer, _ := speed_trainer_init(1.0, 1.5, 0.25, 1)
            sink := make_tr_sink(&r.rec)
            ring_backing: [RING_SLOTS]Transport_Command
            ring: Ring(Transport_Command)
            _ = ring_init(&ring, ring_backing[:], RING_SLOTS)
            p := ring_producer(&ring)
            c := ring_consumer(&ring)
            if scenario == .Wrap {
                // One-tick loop (50 frames at speed 1, less at trainer
                // speeds >= 1): every block of >= 64 frames from the loop
                // start wraps at least once.
                rig_do(t, &r, cmd_set_loop(Loop_Region{10, 11, true}))
                rig_do(t, &r, cmd_set_speed_trainer(trainer, true))
                rig_do(t, &r, cmd_seek_tick(10))
            }
            rig_do(t, &r, cmd_play())

            budget_ns := f64(frames) / 48000.0 * 1e9
            samples: [ITER]i64
            operations := 0
            overruns := 0
            dispatched := 0
            for i in 0 ..< ITER {
                // Untimed preparation.
                #partial switch scenario {
                case .Dense:
                    _ = transport_apply_command(&r.f.transport, cmd_seek_tick(0), &sink)
                    _ = transport_apply_command(&r.f.transport, cmd_play(), &sink)
                case .Full_Drain:
                    for _ in 0 ..< RING_SLOTS {
                        _ = producer_try_push(p, cmd_set_speed(1.0))
                    }
                }
                rec_reset(&r.rec)
                start := now_ns()
                #partial switch scenario {
                case .Seek:
                    _ = transport_apply_command(&r.f.transport, cmd_seek_tick(10), &sink)
                    _ = transport_process_block(&r.f.transport, frames, &sink)
                    operations += 2
                case .Full_Drain:
                    _ = transport_drain_commands(&r.f.transport, c, &sink, DRAIN_UNLIMITED)
                    operations += RING_SLOTS
                case:
                    _ = transport_process_block(&r.f.transport, frames, &sink)
                    operations += 1
                }
                samples[i] = now_ns() - start
                if f64(samples[i]) > budget_ns {
                    overruns += 1
                }
                for j in 0 ..< r.rec.n {
                    if r.rec.items[j].kind == .Event {
                        dispatched += 1
                    }
                }
            }
            if scenario == .Dense {
                testing.expect(t, dispatched == 64 * ITER, "dense blocks must dispatch all 64 events every iteration")
            }
            if scenario == .Empty {
                testing.expect(t, dispatched == 0, "empty blocks dispatch nothing")
            }
            if scenario == .Wrap {
                testing.expect(t, transport_snapshot(&r.f.transport).loop_pass >= u32(ITER), "every wrap iteration must wrap at least once")
            }
            sorted := samples
            sort_i64(sorted[:])
            median := f64(sorted[ITER / 2])
            p99 := f64(sorted[ITER * 99 / 100])
            maxv := f64(sorted[ITER - 1])
            backing_bytes := len(input) * size_of(Tick_Event(Midi)) +
                len(r.f.transport.checkpoints) * size_of(Active_Notes) +
                len(r.f.tempo.segments) * size_of(Tempo_Segment) +
                RING_SLOTS * size_of(Transport_Command)
            log.infof(
                "scenario=%v frames=%d iterations=%d operations=%d median=%.0fns p99=%.0fns max=%.0fns budget=%.0fns overruns=%d storage=%dB backing=%dB dispatched=%d",
                scenario,
                frames,
                ITER,
                operations,
                median,
                p99,
                maxv,
                budget_ns,
                overruns,
                size_of(Transport(Midi)),
                backing_bytes,
                dispatched,
            )
            testing.expect(t, median < budget_ns, "median block time exceeds the real-time budget")
        }
    }
}
