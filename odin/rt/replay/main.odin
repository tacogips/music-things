package main

// Replays ITF traces produced by `quint run odin/rt/spec/{ring,scheduler,clock,transport}.qnt
// --out-itf=...` against the production rt package. The model is selected from
// the trace's declared variables. Usage: replay TRACE...
//
// Exit codes: 0 all traces replayed, 1 a trace failed (the first failing trace
// stops the run; the step, action and differing fields go to stderr), 2 usage,
// 3 leak or bad free in the driver. No hardware, network or personal files.

import "core:fmt"
import "core:mem"
import "core:os"
import q "../../../quint-odin"

Model :: enum {
    Unknown,
    Ring,
    Scheduler,
    Clock,
    Transport,
}

// Unreadable or malformed traces are routed to the ring driver, whose
// replay_file reports the READ/PARSE failure with the usual diagnostics.
model_of :: proc(path: string) -> (Model, int) {
    tr: q.Trace
    derr, oerr := q.read_trace(&tr, path, context.allocator)
    if oerr != nil || derr != nil { return .Unknown, 0 }
    defer q.destroy_trace(&tr)
    for v in tr.vars {
        if v == "sample_out" { return .Clock, len(tr.states) }
        if v == "queue" { return .Transport, len(tr.states) }
    }
    for v in tr.vars {
        if v == "cursor" { return .Scheduler, len(tr.states) }
    }
    return .Ring, len(tr.states)
}

run :: proc() -> int {
    args := os.args
    if len(args) < 2 {
        fmt.eprintfln("usage: %s TRACE...", args[0])
        return 2
    }
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)
    context.allocator = mem.tracking_allocator(&track)

    passed := 0
    for path in args[1:] {
        f: q.Failure
        ok: bool
        model, steps := model_of(path)
        switch model {
        case .Scheduler:
            ok = q.replay_file(sched_driver(), path, &f)
        case .Clock:
            ok = q.replay_file(clock_driver(), path, &f)
        case .Transport:
            ok = q.replay_file(transport_driver(), path, &f)
        case .Ring, .Unknown:
            ok = q.replay_file(ring_driver(), path, &f)
        }
        if !ok {
            q.print_failure(f, args[0])
            q.destroy_failure(&f)
            return 1
        }
        passed += 1
        fmt.printfln("replayed %d steps of %s", steps, path)
    }
    if len(track.allocation_map) > 0 || len(track.bad_free_array) > 0 {
        fmt.eprintfln("memory error: %d leaked allocations, %d bad frees", len(track.allocation_map), len(track.bad_free_array))
        return 3
    }
    fmt.printfln("Replayed %d traces (rt) leaks=0 bad_frees=0", passed)
    return 0
}

main :: proc() {
    os.exit(run())
}
