package rt

import "core:testing"

Sched_Fixture :: struct {
    storage: [128]Timed_Event(u32),
    scratch: [128]Timed_Event(u32),
    sched:   Sample_Scheduler(u32),
    rec:     Recorder,
}

ev :: proc(sample: u64, order: u32, id: u32) -> Timed_Event(u32) {
    return Timed_Event(u32){sample = sample, order = order, payload = id}
}

// Expect the recorder to hold exactly `want` as (kind, a, b/id) triples.
Want :: struct {
    kind: Rec_Kind,
    a:    int,
    b:    int, // frames for Render, id for Event
}

expect_log :: proc(t: ^testing.T, rec: ^Recorder, want: []Want, loc := #caller_location) {
    testing.expect(t, !rec.overflow, "recorder overflow", loc = loc)
    testing.expect_value(t, rec.n, len(want), loc)
    for i in 0 ..< min(rec.n, len(want)) {
        got := rec.items[i]
        testing.expect_value(t, got.kind, want[i].kind, loc)
        testing.expect_value(t, got.a, want[i].a, loc)
        if want[i].kind == .Event {
            testing.expect_value(t, int(got.id), want[i].b, loc)
        } else {
            testing.expect_value(t, got.b, want[i].b, loc)
        }
    }
}

@(test)
scheduler_reference_split_and_ties :: proc(t: ^testing.T) {
    f: Sched_Fixture
    input := [?]Timed_Event(u32){ev(128, 0, 4), ev(64, 2, 3), ev(64, 1, 2), ev(0, 0, 1)}
    testing.expect_value(t, scheduler_init(&f.sched, f.storage[:], f.scratch[:], input[:]), Sched_Error.None)
    sink := make_sched_sink(&f.rec)

    testing.expect_value(t, scheduler_process_block(&f.sched, 128, &sink), Block_Status.Ok)
    testing.expect_value(t, scheduler_playhead(&f.sched), u64(128))
    testing.expect_value(t, scheduler_remaining_events(&f.sched), 1)
    testing.expect(t, !scheduler_is_finished(&f.sched), "not finished")
    expect_log(t, &f.rec, []Want{{.Event, 0, 1}, {.Render, 0, 64}, {.Event, 64, 2}, {.Event, 64, 3}, {.Render, 64, 64}})

    rec_reset(&f.rec)
    testing.expect_value(t, scheduler_process_block(&f.sched, 64, &sink), Block_Status.Ok)
    testing.expect_value(t, scheduler_playhead(&f.sched), u64(192))
    testing.expect(t, scheduler_is_finished(&f.sched), "finished")
    // Event 4 fires only in the next block, at its own sample (128), offset 0.
    expect_log(t, &f.rec, []Want{{.Event, 0, 4}, {.Render, 0, 64}})
}

@(test)
scheduler_equal_order_preserves_input_index :: proc(t: ^testing.T) {
    f: Sched_Fixture
    // Same sample and order: input order must survive the sort.
    input := [?]Timed_Event(u32){ev(10, 5, 1), ev(10, 5, 2), ev(3, 9, 3), ev(10, 5, 4), ev(10, 1, 5), ev(3, 9, 6)}
    _ = scheduler_init(&f.sched, f.storage[:], f.scratch[:], input[:])
    sink := make_sched_sink(&f.rec)
    _ = scheduler_process_block(&f.sched, 20, &sink)
    want := []Want{{.Render, 0, 3}, {.Event, 3, 3}, {.Event, 3, 6}, {.Render, 3, 7}, {.Event, 10, 5}, {.Event, 10, 1}, {.Event, 10, 2}, {.Event, 10, 4}, {.Render, 10, 10}}
    expect_log(t, &f.rec, want)
}

@(test)
scheduler_empty_zero_and_last_frame :: proc(t: ^testing.T) {
    f: Sched_Fixture
    sink := make_sched_sink(&f.rec)
    testing.expect_value(t, scheduler_init(&f.sched, f.storage[:], f.scratch[:], []Timed_Event(u32){}), Sched_Error.None)
    testing.expect(t, scheduler_is_finished(&f.sched), "empty is finished")
    _ = scheduler_process_block(&f.sched, 32, &sink)
    expect_log(t, &f.rec, []Want{{.Render, 0, 32}})
    testing.expect_value(t, scheduler_playhead(&f.sched), u64(32))

    // Zero frames change nothing and render nothing.
    rec_reset(&f.rec)
    testing.expect_value(t, scheduler_process_block(&f.sched, 0, &sink), Block_Status.Ok)
    testing.expect_value(t, f.rec.n, 0)
    testing.expect_value(t, scheduler_playhead(&f.sched), u64(32))

    // An event on the last frame of the block fires in that block.
    input := [?]Timed_Event(u32){ev(63, 0, 7)}
    _ = scheduler_init(&f.sched, f.storage[:], f.scratch[:], input[:])
    _ = scheduler_process_block(&f.sched, 64, &sink)
    expect_log(t, &f.rec, []Want{{.Render, 0, 63}, {.Event, 63, 7}, {.Render, 63, 1}})
    // An event at the first frame of the next block waits for it.
    rec_reset(&f.rec)
    input2 := [?]Timed_Event(u32){ev(64, 0, 8)}
    _ = scheduler_init(&f.sched, f.storage[:], f.scratch[:], input2[:])
    _ = scheduler_process_block(&f.sched, 64, &sink)
    expect_log(t, &f.rec, []Want{{.Render, 0, 64}})
    testing.expect_value(t, scheduler_remaining_events(&f.sched), 1)
}

@(test)
scheduler_seek_and_replay :: proc(t: ^testing.T) {
    f: Sched_Fixture
    input := [?]Timed_Event(u32){ev(10, 0, 1), ev(50, 0, 2), ev(100, 0, 3)}
    _ = scheduler_init(&f.sched, f.storage[:], f.scratch[:], input[:])
    sink := make_sched_sink(&f.rec)
    scheduler_seek(&f.sched, 50)
    testing.expect_value(t, scheduler_playhead(&f.sched), u64(50))
    testing.expect_value(t, scheduler_remaining_events(&f.sched), 2)
    _ = scheduler_process_block(&f.sched, 60, &sink)
    expect_log(t, &f.rec, []Want{{.Event, 0, 2}, {.Render, 0, 50}, {.Event, 50, 3}, {.Render, 50, 10}})
    testing.expect(t, scheduler_is_finished(&f.sched), "finished")

    rec_reset(&f.rec)
    scheduler_seek(&f.sched, 0)
    testing.expect_value(t, scheduler_remaining_events(&f.sched), 3)
    _ = scheduler_process_block(&f.sched, 20, &sink)
    expect_log(t, &f.rec, []Want{{.Render, 0, 10}, {.Event, 10, 1}, {.Render, 10, 10}})

    // Seeking between ties lower-bounds the cursor: all ties at the destination remain.
    input2 := [?]Timed_Event(u32){ev(5, 0, 1), ev(5, 1, 2), ev(5, 2, 3), ev(9, 0, 4)}
    _ = scheduler_init(&f.sched, f.storage[:], f.scratch[:], input2[:])
    scheduler_seek(&f.sched, 5)
    testing.expect_value(t, scheduler_remaining_events(&f.sched), 4)
    scheduler_seek(&f.sched, 6)
    testing.expect_value(t, scheduler_remaining_events(&f.sched), 1)
    scheduler_seek(&f.sched, max(u64))
    testing.expect_value(t, scheduler_remaining_events(&f.sched), 0)
}

@(test)
scheduler_saturating_playhead :: proc(t: ^testing.T) {
    f: Sched_Fixture
    input := [?]Timed_Event(u32){ev(max(u64) - 5, 0, 1), ev(max(u64), 0, 2)}
    _ = scheduler_init(&f.sched, f.storage[:], f.scratch[:], input[:])
    sink := make_sched_sink(&f.rec)
    scheduler_seek(&f.sched, max(u64) - 10)
    _ = scheduler_process_block(&f.sched, 100, &sink)
    // The whole request renders even though the playhead saturates; the event at
    // u64 maximum stays pending under the exclusive-end convention.
    expect_log(t, &f.rec, []Want{{.Render, 0, 5}, {.Event, 5, 1}, {.Render, 5, 95}})
    testing.expect_value(t, scheduler_playhead(&f.sched), max(u64))
    testing.expect_value(t, scheduler_remaining_events(&f.sched), 1)
    rec_reset(&f.rec)
    testing.expect_value(t, scheduler_process_block(&f.sched, 0, nil), Block_Status.Ok)
    testing.expect_value(t, scheduler_process_block(&f.sched, 0, &sink), Block_Status.Ok)
    testing.expect_value(t, scheduler_playhead(&f.sched), max(u64))
    testing.expect_value(t, scheduler_remaining_events(&f.sched), 1)
    expect_log(t, &f.rec, []Want{})
    _ = scheduler_process_block(&f.sched, 10, &sink)
    expect_log(t, &f.rec, []Want{{.Render, 0, 10}})
    testing.expect_value(t, scheduler_remaining_events(&f.sched), 1)
}

// Review F6: a nil sink is a reported error, not a crash, and changes nothing.
@(test)
scheduler_nil_sink_is_rejected :: proc(t: ^testing.T) {
    f: Sched_Fixture
    input := [?]Timed_Event(u32){ev(1, 0, 1)}
    _ = scheduler_init(&f.sched, f.storage[:], f.scratch[:], input[:])
    testing.expect_value(t, scheduler_process_block(&f.sched, 8, nil), Block_Status.Missing_Callback)
    testing.expect_value(t, scheduler_playhead(&f.sched), u64(0))
    testing.expect_value(t, scheduler_remaining_events(&f.sched), 1)
}

@(test)
scheduler_rejects_bad_calls_without_mutation :: proc(t: ^testing.T) {
    f: Sched_Fixture
    input := [?]Timed_Event(u32){ev(1, 0, 1)}
    _ = scheduler_init(&f.sched, f.storage[:], f.scratch[:], input[:], 100)
    sink := make_sched_sink(&f.rec)
    testing.expect_value(t, scheduler_process_block(&f.sched, -1, &sink), Block_Status.Frames_Out_Of_Range)
    testing.expect_value(t, scheduler_process_block(&f.sched, 101, &sink), Block_Status.Frames_Out_Of_Range)
    bad := Event_Sink(u32){user = &f.rec}
    testing.expect_value(t, scheduler_process_block(&f.sched, 10, &bad), Block_Status.Missing_Callback)
    testing.expect_value(t, f.rec.n, 0)
    testing.expect_value(t, scheduler_playhead(&f.sched), u64(0))
    testing.expect_value(t, scheduler_remaining_events(&f.sched), 1)

    // Preparation errors leave the live scheduler untouched.
    small: [1]Timed_Event(u32)
    two := [?]Timed_Event(u32){ev(1, 0, 1), ev(2, 0, 2)}
    testing.expect_value(t, scheduler_init(&f.sched, small[:], f.scratch[:], two[:]), Sched_Error.Short_Storage)
    testing.expect_value(t, scheduler_init(&f.sched, f.storage[:], small[:], two[:]), Sched_Error.Short_Storage)
    testing.expect_value(t, scheduler_init(&f.sched, f.storage[:], f.scratch[:], two[:], -4), Sched_Error.Invalid_Argument)
    testing.expect_value(
        t,
        scheduler_init(&f.sched, f.storage[:], f.scratch[:], two[:], ABSOLUTE_MAX_BLOCK_FRAMES + 1),
        Sched_Error.Invalid_Argument,
    )
    testing.expect_value(t, scheduler_remaining_events(&f.sched), 1)
}

// Differential check against an independent per-frame scan.
@(test)
scheduler_differential_against_per_frame_scan :: proc(t: ^testing.T) {
    for seed in 1 ..< u64(60) {
        f: Sched_Fixture
        rng := Rng{state = seed * 0x9E3779B97F4A7C15}
        n := int(rng_below(&rng, 40))
        input: [48]Timed_Event(u32)
        for i in 0 ..< n {
            input[i] = ev(rng_below(&rng, 300), u32(rng_below(&rng, 3)), u32(i))
        }
        testing.expect_value(t, scheduler_init(&f.sched, f.storage[:], f.scratch[:], input[:n]), Sched_Error.None)

        // Reference order: repeated selection of the minimum (sample, order, index).
        used: [48]bool
        expected: [48]u32
        for k in 0 ..< n {
            best := -1
            for i in 0 ..< n {
                if used[i] {
                    continue
                }
                if best < 0 ||
                   input[i].sample < input[best].sample ||
                   (input[i].sample == input[best].sample && input[i].order < input[best].order) {
                    best = i
                }
            }
            used[best] = true
            expected[k] = input[best].payload
        }

        sink := make_sched_sink(&f.rec)
        base := u64(0)
        next_event := 0
        for base < 320 {
            frames := 1 + int(rng_below(&rng, 70))
            rec_reset(&f.rec)
            testing.expect_value(t, scheduler_process_block(&f.sched, frames, &sink), Block_Status.Ok)
            testing.expect(t, !f.rec.overflow, "recorder overflow")
            pos := 0
            for i in 0 ..< f.rec.n {
                item := f.rec.items[i]
                switch item.kind {
                case .Render:
                    testing.expect_value(t, item.a, pos) // contiguous coverage
                    testing.expect(t, item.b > 0, "positive spans only")
                    pos += item.b
                case .Event:
                    testing.expect_value(t, item.a, pos) // fires before its frame renders
                    testing.expect(t, next_event < n, "no extra events")
                    if next_event < n {
                        testing.expect_value(t, item.id, expected[next_event])
                        id := int(item.id)
                        testing.expect_value(t, input[id].sample, base + u64(item.a)) // exact sample
                    }
                    next_event += 1
                case .Note_Off:
                    testing.fail_now(t, "scheduler never emits note-offs")
                }
            }
            testing.expect_value(t, pos, frames) // exactly [0, F)
            base += u64(frames)
            testing.expect_value(t, scheduler_playhead(&f.sched), base)
        }
        // Every event with sample < final playhead fired exactly once.
        due := 0
        for i in 0 ..< n {
            if input[i].sample < base {
                due += 1
            }
        }
        testing.expect_value(t, next_event, due)
        testing.expect_value(t, scheduler_remaining_events(&f.sched), n - due)
    }
}

@(test)
scheduler_hot_path_does_not_allocate :: proc(t: ^testing.T) {
    f: Sched_Fixture
    input := [?]Timed_Event(u32){ev(0, 0, 1), ev(64, 0, 2), ev(64, 1, 3), ev(100, 0, 4)}
    _ = scheduler_init(&f.sched, f.storage[:], f.scratch[:], input[:])
    sink := make_sched_sink(&f.rec)
    counter: Alloc_Counter
    {
        context.allocator = counting_allocator(&counter)
        context.temp_allocator = counting_allocator(&counter)
        for _ in 0 ..< 200 {
            rec_reset(&f.rec)
            scheduler_seek(&f.sched, 0)
            _ = scheduler_process_block(&f.sched, 128, &sink)
            _ = scheduler_process_block(&f.sched, 0, &sink)
            _ = scheduler_process_block(&f.sched, -1, &sink) // failure path
            _ = scheduler_remaining_events(&f.sched)
        }
    }
    testing.expect_value(t, alloc_total_calls(&counter), u64(0))
    testing.expect_value(t, counter.bytes, u64(0))
}

@(test)
scheduler_zero_blocks_defer_ordered_ties :: proc(t: ^testing.T) {
    f: Sched_Fixture
    input := [?]Timed_Event(u32){ev(3, 1, 30), ev(3, 0, 10), ev(3, 0, 20)}
    testing.expect_value(t, scheduler_init(&f.sched, f.storage[:], f.scratch[:], input[:]), Sched_Error.None)
    sink := make_sched_sink(&f.rec)
    testing.expect_value(t, scheduler_process_block(&f.sched, 3, &sink), Block_Status.Ok)
    expect_log(t, &f.rec, []Want{{.Render, 0, 3}})
    rec_reset(&f.rec)
    testing.expect_value(t, scheduler_process_block(&f.sched, 0, nil), Block_Status.Ok)
    testing.expect_value(t, scheduler_process_block(&f.sched, 0, &sink), Block_Status.Ok)
    testing.expect_value(t, scheduler_playhead(&f.sched), u64(3))
    testing.expect_value(t, scheduler_remaining_events(&f.sched), 3)
    expect_log(t, &f.rec, []Want{})
    testing.expect_value(t, scheduler_process_block(&f.sched, 1, &sink), Block_Status.Ok)
    expect_log(t, &f.rec, []Want{{.Event, 0, 10}, {.Event, 0, 20}, {.Event, 0, 30}, {.Render, 0, 1}})
    testing.expect_value(t, scheduler_remaining_events(&f.sched), 0)
}
