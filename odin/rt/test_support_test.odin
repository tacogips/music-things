package rt

import "base:intrinsics"
import "core:mem"
import "core:testing"
import "core:time"

// Monotonic nanoseconds for timing batches (never used on a hot path).
now_ns :: proc() -> i64 {
    return time.tick_now()._nsec
}

sort_i64 :: proc(xs: []i64) {
    for i in 1 ..< len(xs) {
        v := xs[i]
        j := i - 1
        for j >= 0 && xs[j] > v {
            xs[j + 1] = xs[j]
            j -= 1
        }
        xs[j + 1] = v
    }
}

// ---------------------------------------------------------------- allocation tracking
//
// Counting allocator: every call, in every mode (alloc, non-zeroed variants,
// resize, free, free-all, query), is counted atomically and fails. It is installed
// as both `context.allocator` and `context.temp_allocator` around measured
// regions. Net live memory is irrelevant: any call at all is a failure.

Alloc_Counter :: struct {
    calls: [mem.Allocator_Mode]u64,
    bytes: u64,
}

counting_allocator_proc :: proc(
    allocator_data: rawptr,
    mode: mem.Allocator_Mode,
    size, alignment: int,
    old_memory: rawptr,
    old_size: int,
    loc := #caller_location,
) -> (
    []byte,
    mem.Allocator_Error,
) {
    c := (^Alloc_Counter)(allocator_data)
    intrinsics.atomic_add_explicit(&c.calls[mode], 1, .Relaxed)
    intrinsics.atomic_add_explicit(&c.bytes, u64(max(size, 0)), .Relaxed)
    return nil, .Out_Of_Memory
}

counting_allocator :: proc(c: ^Alloc_Counter) -> mem.Allocator {
    return mem.Allocator{procedure = counting_allocator_proc, data = c}
}

alloc_total_calls :: proc(c: ^Alloc_Counter) -> u64 {
    total := u64(0)
    for m in mem.Allocator_Mode {
        total += intrinsics.atomic_load_explicit(&c.calls[m], .Relaxed)
    }
    return total
}

// Positive control: the counter must observe context and temp allocations.
@(test)
alloc_counter_positive_control :: proc(t: ^testing.T) {
    c: Alloc_Counter
    {
        context.allocator = counting_allocator(&c)
        context.temp_allocator = counting_allocator(&c)
        a, ea := make([]byte, 16)
        b, eb := make([]byte, 16, context.temp_allocator)
        _ = a
        _ = b
        _ = ea
        _ = eb
    }
    testing.expect(t, alloc_total_calls(&c) >= 2, "counting allocator missed allocations")
    testing.expect(t, c.bytes >= 32, "counting allocator missed bytes")
    testing.expect(t, c.calls[.Alloc] + c.calls[.Alloc_Non_Zeroed] >= 2, "alloc mode not counted")
}

// ---------------------------------------------------------------- deterministic RNG

Rng :: struct {
    state: u64,
}

// xorshift64*: deterministic, no allocation.
rng_next :: proc(r: ^Rng) -> u64 {
    x := r.state
    x ~= x >> 12
    x ~= x << 25
    x ~= x >> 27
    r.state = x
    return x * 0x2545F4914F6CDD1D
}

rng_below :: proc(r: ^Rng, n: u64) -> u64 {
    return rng_next(r) % n
}

// ---------------------------------------------------------------- recorders

Rec_Kind :: enum u8 {
    Event,
    Note_Off,
    Render,
}

Rec_Item :: struct {
    kind: Rec_Kind,
    a:    int, // offset
    b:    int, // frames (Render), channel (Note_Off)
    c:    int, // note (Note_Off)
    id:   u32, // payload id (Event)
}

REC_CAP :: 512

// Fixed storage; overflow is recorded and fails tests explicitly.
Recorder :: struct {
    items:    [REC_CAP]Rec_Item,
    n:        int,
    overflow: bool,
}

rec_push :: proc(r: ^Recorder, item: Rec_Item) {
    if r.n >= REC_CAP {
        r.overflow = true
        return
    }
    r.items[r.n] = item
    r.n += 1
}

rec_reset :: proc(r: ^Recorder) {
    r.n = 0
    r.overflow = false
}

// Scheduler payload: a plain id.
sched_on_event :: proc(user: rawptr, offset: int, event: ^u32) {
    rec_push((^Recorder)(user), Rec_Item{kind = .Event, a = offset, id = event^})
}

sched_on_render :: proc(user: rawptr, offset: int, frames: int) {
    rec_push((^Recorder)(user), Rec_Item{kind = .Render, a = offset, b = frames})
}

make_sched_sink :: proc(r: ^Recorder) -> Event_Sink(u32) {
    return Event_Sink(u32){user = r, on_event = sched_on_event, render = sched_on_render}
}

// Transport payload: MIDI-like.
Midi_Kind :: enum u8 {
    Note_On,
    Note_Off,
    Control,
}

Midi :: struct {
    kind: Midi_Kind,
    ch:   u8,
    note: u8,
    id:   u32,
}

midi_classify :: proc(p: ^Midi) -> Note_Action {
    switch p.kind {
    case .Note_On:
        return Note_Action{kind = .On, channel = p.ch, note = p.note}
    case .Note_Off:
        return Note_Action{kind = .Off, channel = p.ch, note = p.note}
    case .Control:
        return Note_Action{}
    }
    return Note_Action{}
}

tr_on_event :: proc(user: rawptr, offset: int, event: ^Midi) {
    rec_push((^Recorder)(user), Rec_Item{kind = .Event, a = offset, id = event.id})
}

tr_on_note_off :: proc(user: rawptr, offset: int, channel: u8, note: u8) {
    rec_push((^Recorder)(user), Rec_Item{kind = .Note_Off, a = offset, b = int(channel), c = int(note)})
}

tr_on_render :: proc(user: rawptr, offset: int, frames: int) {
    rec_push((^Recorder)(user), Rec_Item{kind = .Render, a = offset, b = frames})
}

make_tr_sink :: proc(r: ^Recorder) -> Transport_Sink(Midi) {
    return Transport_Sink(Midi){user = r, on_event = tr_on_event, on_note_off = tr_on_note_off, render = tr_on_render}
}

// Absolute-frame timeline for transport tests: replays the recorder, adding the
// block's start frame to offsets. Absolute events are (frame, id).
Abs_Event :: struct {
    frame: u64,
    id:    u32,
}

// ---------------------------------------------------------------- transport fixtures

// 48 kHz, 480 PPQN, 120 BPM: one tick = 50 frames at speed 1.
Fixture :: struct {
    segs:        [8]Tempo_Segment,
    tscratch:    [16]Tempo_Change,
    events:      [64]Tick_Event(Midi),
    sort:        [64]Tick_Event(Midi),
    checkpoints: [64]Active_Notes,
    tempo:       Tempo_Map,
    transport:   Transport(Midi),
}

fixture_init :: proc(
    f: ^Fixture,
    input: []Tick_Event(Midi),
    interval: int = 2,
    changes: []Tempo_Change = nil,
) -> bool {
    e: Clock_Error
    if changes == nil {
        e = tempo_map_init_constant(&f.tempo, f.segs[:], f.tscratch[:], 48000, 480, 120)
    } else {
        e = tempo_map_init(&f.tempo, f.segs[:], f.tscratch[:], 48000, 480, changes)
    }
    if e != .None {
        return false
    }
    err := transport_init(
        &f.transport,
        f.tempo,
        f.events[:],
        f.sort[:],
        input,
        f.checkpoints[:],
        interval,
        midi_classify,
    )
    return err == .None
}
